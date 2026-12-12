package com.miniplayer.app.core.diag

import java.io.File
import java.io.PrintWriter
import java.io.StringWriter
import java.time.ZoneId
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Lightweight crash-only persistence (`last_crash.txt`).
 *
 * Invariants:
 * - Strictly 0 disk writes at startup or during normal operation (parent directory is not even
 *   created until an uncaught exception actually happens).
 * - On uncaught exception: formats timestamp, thread name, stack trace, and last 40 ring-buffer
 *   entries, redacts via [DiagnosticLogRedactor], caps UTF-8 size to ≤ 32 KiB, and writes
 *   synchronously to [crashFile] inside `runCatching`, always chaining to the previous handler.
 * - On read at Feedback export time: included ONLY if file exists and `nowMs - mtime <= 30 min`.
 *   Stale files older than 24 hours are cleaned up lazily.
 */
object CrashLogRecorder {
    const val DIAG_DIR_NAME = "diag"
    const val CRASH_FILE_NAME = "last_crash.txt"
    const val MAX_CRASH_BYTES = 32 * 1024
    const val MAX_RECENT_RING_LINES = 40
    const val INCLUSION_MAX_AGE_MS = 30L * 60L * 1000L
    const val STALE_DELETE_AGE_MS = 24L * 60L * 60L * 1000L
    private const val STACK_TRACE_BUDGET_BYTES = 20 * 1024

    private val installed = AtomicBoolean(false)

    fun crashFileIn(filesDir: File): File = File(File(filesDir, DIAG_DIR_NAME), CRASH_FILE_NAME)

    /**
     * Installs the process-wide uncaught exception hook at most once. Performs zero disk I/O.
     */
    fun install(
        filesDir: File,
        ringBuffer: AppDiagLog = AppDiagLog.shared,
        clock: () -> Long = System::currentTimeMillis,
        zone: () -> ZoneId = ZoneId::systemDefault,
    ): Boolean {
        if (!installed.compareAndSet(false, true)) return false
        val targetFile = crashFileIn(filesDir)
        val previous = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler(
            createHandler(
                crashFile = targetFile,
                recentLinesProvider = { ringBuffer.snapshotLast(MAX_RECENT_RING_LINES) },
                previousHandler = previous,
                clock = clock,
                zone = zone,
            ),
        )
        return true
    }

    /** Creates a testable handler wrapping [previousHandler] without touching global state. */
    fun createHandler(
        crashFile: File,
        recentLinesProvider: () -> List<String>,
        previousHandler: Thread.UncaughtExceptionHandler?,
        clock: () -> Long = System::currentTimeMillis,
        zone: () -> ZoneId = ZoneId::systemDefault,
    ): Thread.UncaughtExceptionHandler = Thread.UncaughtExceptionHandler { thread, throwable ->
        try {
            recordCrash(
                crashFile = crashFile,
                threadName = thread.name,
                throwable = throwable,
                recentLines = runCatching { recentLinesProvider() }.getOrDefault(emptyList()),
                epochMs = clock(),
                zone = zone(),
            )
        } catch (_: Throwable) {
            // Never suppress crash propagation.
        } finally {
            previousHandler?.uncaughtException(thread, throwable)
        }
    }

    fun formatCrashReport(
        threadName: String,
        throwable: Throwable,
        recentLines: List<String>,
        epochMs: Long = System.currentTimeMillis(),
        zone: ZoneId = ZoneId.systemDefault(),
        maxBytes: Int = MAX_CRASH_BYTES,
    ): String {
        val stackWriter = StringWriter()
        throwable.printStackTrace(PrintWriter(stackWriter))
        val redactedHeader = DiagnosticLogRedactor.redact(
            buildString {
                append("# Crash captured: ").append(AppDiagLog.formatTimestamp(epochMs, zone)).append('\n')
                append("# Thread: ").append(threadName.replace(Regex("\\s+"), " ").trim()).append('\n')
                append("# Exception: ").append(throwable.javaClass.name).append('\n')
            },
        )
        val redactedStack = DiagnosticLogRedactor.redact(stackWriter.toString().trimEnd()) + "\n"

        val out = StringBuilder(minOf(maxBytes, 8 * 1024))
        val headerFit = AppDiagLog.truncatePrefixUtf8(redactedHeader, maxBytes)
        out.append(headerFit)
        var remaining = maxBytes - AppDiagLog.utf8Size(headerFit)

        if (remaining > 0) {
            val stackCap = minOf(STACK_TRACE_BUDGET_BYTES, remaining)
            val fittedStack = if (AppDiagLog.utf8Size(redactedStack) <= stackCap) {
                redactedStack
            } else {
                val suffix = "\n# … stack trace truncated …\n"
                val avail = (stackCap - AppDiagLog.utf8Size(suffix)).coerceAtLeast(0)
                AppDiagLog.truncatePrefixUtf8(redactedStack, avail) + suffix
            }
            out.append(fittedStack)
            remaining -= AppDiagLog.utf8Size(fittedStack)
        }

        val lastLines = recentLines.takeLast(MAX_RECENT_RING_LINES)
        if (lastLines.isNotEmpty() && remaining > 40) {
            val ringHeader = "\n# Recent ring buffer (last ${lastLines.size}):\n"
            val rhBytes = AppDiagLog.utf8Size(ringHeader)
            if (remaining > rhBytes) {
                val ringBody = lastLines.joinToString("\n", postfix = "\n") { DiagnosticLogRedactor.redact(it) }
                val fittedRing = AppDiagLog.truncateNewestUtf8(ringBody, remaining - rhBytes)
                if (fittedRing.isNotEmpty()) {
                    out.append(ringHeader).append(fittedRing)
                }
            }
        }

        return AppDiagLog.truncatePrefixUtf8(out.toString(), maxBytes)
    }

    /** Synchronously writes a redacted ≤ 32 KiB crash snapshot to [crashFile]. */
    fun recordCrash(
        crashFile: File,
        threadName: String,
        throwable: Throwable,
        recentLines: List<String>,
        epochMs: Long = System.currentTimeMillis(),
        zone: ZoneId = ZoneId.systemDefault(),
    ) {
        runCatching {
            val payload = formatCrashReport(
                threadName = threadName,
                throwable = throwable,
                recentLines = recentLines,
                epochMs = epochMs,
                zone = zone,
            )
            crashFile.parentFile?.let { parent ->
                if (!parent.isDirectory) parent.mkdirs()
            }
            crashFile.writeText(payload, Charsets.UTF_8)
        }
    }

    /**
     * Reads [crashFile] ONLY if it exists and `nowMs - lastModified <= maxAgeMs` (30 min).
     * Lazily deletes stale crash files older than [staleDeleteAgeMs] (24h).
     * Performs 0 disk writes when [crashFile] does not exist.
     */
    fun readRecentCrash(
        crashFile: File,
        nowMs: Long = System.currentTimeMillis(),
        maxAgeMs: Long = INCLUSION_MAX_AGE_MS,
        staleDeleteAgeMs: Long = STALE_DELETE_AGE_MS,
    ): String? {
        if (!crashFile.isFile) return null
        val ageMs = nowMs - crashFile.lastModified()
        if (ageMs > staleDeleteAgeMs) {
            runCatching { crashFile.delete() }
            return null
        }
        if (ageMs > maxAgeMs) return null
        val raw = runCatching { crashFile.readText(Charsets.UTF_8) }.getOrNull()?.trim() ?: return null
        if (raw.isEmpty()) return null
        return AppDiagLog.truncatePrefixUtf8(DiagnosticLogRedactor.redact(raw), MAX_CRASH_BYTES)
    }
}
