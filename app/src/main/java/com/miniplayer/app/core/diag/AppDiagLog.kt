package com.miniplayer.app.core.diag

import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

data class DiagLogEntry(
    val epochMs: Long,
    val line: String,
    val utf8Bytes: Int,
)

data class DiagRingStats(
    val entryCount: Int,
    val totalBytes: Int,
    val droppedCount: Long,
)

data class FeedbackLogContext(
    val subject: String,
    val projectAlias: String = AppDiagLog.PROJECT_ALIAS,
    val userTitle: String = "",
    val userDescription: String = "",
    val appVersion: String,
    val versionCode: Int? = null,
    val osVersion: String = "",
    val deviceModel: String = "",
    val localeTag: String = Locale.getDefault().toLanguageTag(),
    val uptimeMs: Long = 0L,
    val stateSnapshotLines: List<String> = emptyList(),
)

/**
 * Pure-JVM bounded in-memory diagnostic ring buffer + on-demand 10-min Feedback log exporter.
 *
 * - Strictly 0 disk I/O during normal operation.
 * - Bounded by BOTH [maxEntries] (default 2000) and [maxBytes] (default 256 KiB UTF-8).
 * - Line format: `YYYY-MM-DDTHH:mm:ss.SSS±HH:MM [TAG] <redacted single-line message>`
 *   (explicit numeric UTC offset, never `Z`).
 * - Redacts BEFORE truncating at [MAX_MESSAGE_CHARS] (4000) on UTF-16 surrogate-safe boundaries.
 * - On-demand export filters to last 10 min ([DEFAULT_WINDOW_MS]) and caps total UTF-8 output
 *   to [MAX_EXPORT_BYTES] (192 KiB) with newest-preserving newline-aligned truncation.
 */
class AppDiagLog(
    val maxEntries: Int = DEFAULT_MAX_ENTRIES,
    val maxBytes: Int = DEFAULT_MAX_BYTES,
    private val clock: () -> Long = System::currentTimeMillis,
    private val zone: () -> ZoneId = ZoneId::systemDefault,
) {
    private val lock = Any()
    private val ring = ArrayDeque<DiagLogEntry>()
    private var currentBytes = 0
    private var droppedCount = 0L

    fun record(tag: String, message: String) {
        val nowMs = clock()
        val line = formatLine(nowMs, zone(), tag, message)
        val byteLen = line.toByteArray(Charsets.UTF_8).size + 1 // +1 for '\n'
        synchronized(lock) {
            if (byteLen > maxBytes || maxEntries <= 0) {
                droppedCount++
                return
            }
            while (ring.size >= maxEntries || currentBytes + byteLen > maxBytes) {
                val evicted = ring.removeFirstOrNull() ?: break
                currentBytes -= evicted.utf8Bytes
                droppedCount++
            }
            ring.addLast(DiagLogEntry(epochMs = nowMs, line = line, utf8Bytes = byteLen))
            currentBytes += byteLen
        }
    }

    inline fun record(tag: String, message: () -> String) {
        val text = runCatching(message).getOrElse { "<message failed: ${it.javaClass.simpleName}>" }
        record(tag, text)
    }

    fun stats(): DiagRingStats = synchronized(lock) {
        DiagRingStats(entryCount = ring.size, totalBytes = currentBytes, droppedCount = droppedCount)
    }

    /** Returns entries recorded within `[nowMs - windowMs, +inf)` in chronological order. */
    fun snapshotRecent(
        windowMs: Long = DEFAULT_WINDOW_MS,
        nowMs: Long = clock(),
    ): List<String> {
        val cutoff = nowMs - windowMs.coerceAtLeast(0L)
        return synchronized(lock) {
            ring.filter { it.epochMs >= cutoff }.map { it.line }
        }
    }

    /** Returns up to the newest [limit] formatted entries (used by [CrashLogRecorder]). */
    fun snapshotLast(limit: Int = 40): List<String> {
        if (limit <= 0) return emptyList()
        return synchronized(lock) {
            val fromIndex = (ring.size - limit).coerceAtLeast(0)
            val result = ArrayList<String>(ring.size - fromIndex)
            for (i in fromIndex until ring.size) {
                result.add(ring[i].line)
            }
            result
        }
    }

    fun clear() {
        synchronized(lock) {
            ring.clear()
            currentBytes = 0
            droppedCount = 0L
        }
    }

    /**
     * Composes a self-contained ≤ 192 KiB UTF-8 diagnostic log attachment containing:
     * 1. Header & User Report (`Subject:`, `Project:`, user title/description, device/app snapshot)
     * 2. `[PREVIOUS CRASH]` (if provided, ≤ 32 KiB)
     * 3. `[APP RING BUFFER — last 10m]` (up to 112 KiB, newest-preserving truncation)
     * 4. `[SYSTEM LOG — last 10m]` (remaining budget up to 64 KiB, newest-preserving truncation)
     */
    fun exportRecentFeedbackLog(
        context: FeedbackLogContext,
        previousCrash: String? = null,
        systemLogLines: List<String> = emptyList(),
        windowMs: Long = DEFAULT_WINDOW_MS,
        nowMs: Long = clock(),
        exportZone: ZoneId = zone(),
        maxTotalBytes: Int = MAX_EXPORT_BYTES,
    ): String {
        val ringStats = stats()
        val recentLines = snapshotRecent(windowMs = windowMs, nowMs = nowMs)

        val header = buildHeader(
            context = context,
            generatedAtMs = nowMs,
            exportZone = exportZone,
            windowMs = windowMs,
            ringStats = ringStats,
        )
        val headerBytes = utf8Size(header)
        if (headerBytes >= maxTotalBytes) {
            return truncatePrefixUtf8(header, maxTotalBytes)
        }

        val out = StringBuilder(minOf(maxTotalBytes, 32 * 1024))
        out.append(header)
        var remaining = maxTotalBytes - headerBytes

        // 2. [PREVIOUS CRASH] (up to 32 KiB, always preserved when present)
        val cleanCrash = previousCrash?.trim()?.takeIf { it.isNotEmpty() }
            ?.let { DiagnosticLogRedactor.redact(it) }
        if (cleanCrash != null && remaining > 64) {
            val sectionHeader = "\n[PREVIOUS CRASH]\n"
            val shBytes = utf8Size(sectionHeader)
            val crashBudget = minOf(MAX_CRASH_SECTION_BYTES, remaining - shBytes)
            if (crashBudget > 0) {
                val fittedCrash = ensureTrailingNewline(truncatePrefixUtf8(cleanCrash, crashBudget))
                val totalSectionBytes = shBytes + utf8Size(fittedCrash)
                if (totalSectionBytes <= remaining) {
                    out.append(sectionHeader).append(fittedCrash)
                    remaining -= totalSectionBytes
                }
            }
        }

        // 3. [APP RING BUFFER — last 10m] (priority budget: up to 112 KiB)
        val ringSectionHeader = "\n[APP RING BUFFER — last ${windowMinutesLabel(windowMs)}]\n"
        val ringShBytes = utf8Size(ringSectionHeader)
        if (remaining > ringShBytes) {
            val rawRingBody = if (recentLines.isEmpty()) {
                "# (no app log entries in the last ${windowMinutesLabel(windowMs)})\n"
            } else {
                recentLines.joinToString("\n", postfix = "\n") { DiagnosticLogRedactor.redact(it) }
            }
            val ringBudget = minOf(MAX_APP_RING_SECTION_BYTES, remaining - ringShBytes)
            val fittedRing = truncateNewestUtf8(rawRingBody, ringBudget)
            val sectionBytes = ringShBytes + utf8Size(fittedRing)
            if (sectionBytes <= remaining) {
                out.append(ringSectionHeader).append(fittedRing)
                remaining -= sectionBytes
            }
        }

        // 4. [SYSTEM LOG — last 10m] (remaining budget, max 64 KiB)
        val sysSectionHeader = "\n[SYSTEM LOG — last ${windowMinutesLabel(windowMs)}]\n"
        val sysShBytes = utf8Size(sysSectionHeader)
        if (remaining > sysShBytes) {
            val rawSysBody = if (systemLogLines.isEmpty()) {
                "# (no system logcat entries captured)\n"
            } else {
                systemLogLines.joinToString("\n", postfix = "\n") { DiagnosticLogRedactor.redact(it) }
            }
            val sysBudget = minOf(MAX_SYSTEM_LOG_SECTION_BYTES, remaining - sysShBytes)
            val fittedSys = truncateNewestUtf8(rawSysBody, sysBudget)
            val sectionBytes = sysShBytes + utf8Size(fittedSys)
            if (sectionBytes <= remaining) {
                out.append(sysSectionHeader).append(fittedSys)
            }
        }

        return out.toString()
    }

    private fun buildHeader(
        context: FeedbackLogContext,
        generatedAtMs: Long,
        exportZone: ZoneId,
        windowMs: Long,
        ringStats: DiagRingStats,
    ): String {
        val raw = buildString {
            append("# MiniPlayer Diagnostic Log\n")
            append("Subject: ").append(collapseSingleLine(context.subject)).append('\n')
            append("Project: ").append(collapseSingleLine(context.projectAlias).ifEmpty { PROJECT_ALIAS }).append('\n')
            val cleanTitle = collapseSingleLine(context.userTitle)
            if (cleanTitle.isNotEmpty()) {
                append("User Title: ").append(cleanTitle).append('\n')
            }
            val cleanDesc = context.userDescription
                .replace("\r\n", "\n")
                .replace('\r', '\n')
                .trim()
            if (cleanDesc.isNotEmpty()) {
                append("User Description:\n").append(cleanDesc).append('\n')
            }
            append("# generated: ").append(formatTimestamp(generatedAtMs, exportZone)).append('\n')
            append("# app: ").append(context.appVersion.trim().ifEmpty { "unknown" })
            context.versionCode?.let { append(" (").append(it).append(')') }
            append('\n')
            if (context.osVersion.isNotBlank()) {
                append("# os: ").append(collapseSingleLine(context.osVersion)).append('\n')
            }
            if (context.deviceModel.isNotBlank()) {
                append("# device: ").append(collapseSingleLine(context.deviceModel)).append('\n')
            }
            if (context.localeTag.isNotBlank()) {
                append("# locale: ").append(collapseSingleLine(context.localeTag)).append('\n')
            }
            append("# uptime: ").append(formatUptime(context.uptimeMs)).append('\n')
            append("# window: ").append(windowMinutesLabel(windowMs)).append('\n')
            append("# ring: entries=").append(ringStats.entryCount)
                .append(" dropped=").append(ringStats.droppedCount)
                .append('\n')
            for (line in context.stateSnapshotLines) {
                val cleaned = collapseSingleLine(line)
                if (cleaned.isNotEmpty()) {
                    append("# state: ").append(cleaned).append('\n')
                }
            }
            append("# ---\n")
        }
        return DiagnosticLogRedactor.redact(raw)
    }

    companion object {
        const val PROJECT_ALIAS = "play"
        const val FILE_PREFIX = "miniplayer-android-diag-"
        const val DEFAULT_MAX_ENTRIES = 2_000
        const val DEFAULT_MAX_BYTES = 256 * 1024
        const val DEFAULT_WINDOW_MS = 600_000L
        const val MAX_MESSAGE_CHARS = 4_000
        const val MAX_EXPORT_BYTES = 192 * 1024
        const val MAX_CRASH_SECTION_BYTES = 32 * 1024
        const val MAX_APP_RING_SECTION_BYTES = 112 * 1024
        const val MAX_SYSTEM_LOG_SECTION_BYTES = 64 * 1024

        const val TAG_APP = "APP"
        const val TAG_PLAYBACK = "PLAYBACK"
        const val TAG_PRACTICE = "PRACTICE"
        const val TAG_SCAN = "SCAN"
        const val TAG_LAN = "LAN"
        const val TAG_UPDATE = "UPDATE"
        const val TAG_GUITAR = "GUITAR"
        const val TAG_TONE = "TONE"
        const val TAG_AUDIO_PERF = "AUDIO_PERF"
        const val TAG_AUDIO_PERF_SPIKE = "AUDIO_PERF_SPIKE"
        const val TAG_UI_HITCH = "UI_HITCH"

        private val TIMESTAMP_FORMATTER: DateTimeFormatter =
            DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ss.SSSxxx")

        private val FILE_STAMP_FORMATTER: DateTimeFormatter =
            DateTimeFormatter.ofPattern("yyyyMMdd-HHmmss")

        /** Process-wide shared in-memory diagnostic ring buffer (zero disk I/O). */
        val shared: AppDiagLog = AppDiagLog()

        /** Process launch timestamp (wall clock) for computing approximate uptime. */
        val processStartMs: Long = System.currentTimeMillis()

        fun log(tag: String, message: String) {
            shared.record(tag, message)
        }

        inline fun log(tag: String, message: () -> String) {
            shared.record(tag, message)
        }

        fun formatTimestamp(epochMs: Long, zone: ZoneId = ZoneId.systemDefault()): String =
            TIMESTAMP_FORMATTER.format(Instant.ofEpochMilli(epochMs).atZone(zone))

        fun exportFileName(epochMs: Long = System.currentTimeMillis(), zone: ZoneId = ZoneId.systemDefault()): String =
            FILE_PREFIX + FILE_STAMP_FORMATTER.format(Instant.ofEpochMilli(epochMs).atZone(zone)) + ".txt"

        fun formatLine(
            epochMs: Long,
            zone: ZoneId,
            tag: String,
            message: String,
        ): String {
            val cleanTag = tag.trim().uppercase(Locale.US)
                .filter { it in 'A'..'Z' || it in '0'..'9' || it == '_' || it == '-' }
                .ifEmpty { TAG_APP }
            // Redact raw message BEFORE collapsing newlines or truncating so line-start anchors
            // match after real newlines and truncation can never bisect a secret token.
            var msg = DiagnosticLogRedactor.redact(message)
                .replace("\r\n", "\\n")
                .replace("\n", "\\n")
                .replace("\r", "\\n")
            if (msg.length > MAX_MESSAGE_CHARS) {
                var cut = MAX_MESSAGE_CHARS
                if (Character.isHighSurrogate(msg[cut - 1])) cut--
                msg = msg.take(cut) + "${DiagnosticLogRedactor.ELLIPSIS}(+${msg.length - cut} chars)"
            }
            return "${formatTimestamp(epochMs, zone)} [$cleanTag] $msg"
        }

        /**
         * Newest-preserving UTF-8 truncation: keeps the tail of [text] at a clean newline boundary
         * preceded by `# … truncated <N> earlier bytes …\n`, guaranteed `<= maxBytes` UTF-8 bytes
         * and never splitting a multi-byte UTF-8 sequence or UTF-16 surrogate pair.
         */
        fun truncateNewestUtf8(text: String, maxBytes: Int): String {
            if (maxBytes <= 0 || text.isEmpty()) return ""
            val rawBytes = text.toByteArray(Charsets.UTF_8)
            if (rawBytes.size <= maxBytes) return text

            val maxMarkerBytes = "# ${DiagnosticLogRedactor.ELLIPSIS} truncated ${rawBytes.size} earlier bytes ${DiagnosticLogRedactor.ELLIPSIS}\n"
                .toByteArray(Charsets.UTF_8).size
            val budget = maxBytes - maxMarkerBytes
            if (budget <= 0) {
                return truncateSuffixUtf8Raw(rawBytes, maxBytes)
            }

            val minStart = rawBytes.size - budget
            var start = if (minStart > 0 && rawBytes[minStart - 1] == '\n'.code.toByte()) {
                minStart
            } else {
                var nl = -1
                for (i in minStart until rawBytes.size) {
                    if (rawBytes[i] == '\n'.code.toByte()) {
                        nl = i
                        break
                    }
                }
                if (nl >= 0 && nl + 1 < rawBytes.size) {
                    nl + 1
                } else {
                    var s = minStart
                    while (s < rawBytes.size && (rawBytes[s].toInt() and 0xC0) == 0x80) {
                        s++
                    }
                    s
                }
            }
            if (start > rawBytes.size) start = rawBytes.size
            val tail = String(rawBytes, start, rawBytes.size - start, Charsets.UTF_8)
            val marker = "# ${DiagnosticLogRedactor.ELLIPSIS} truncated $start earlier bytes ${DiagnosticLogRedactor.ELLIPSIS}\n"
            return marker + tail
        }

        /** Prefix-preserving UTF-8 truncation (used for headers/crash stack tops), scalar-boundary safe. */
        fun truncatePrefixUtf8(text: String, maxBytes: Int): String {
            if (maxBytes <= 0 || text.isEmpty()) return ""
            val rawBytes = text.toByteArray(Charsets.UTF_8)
            if (rawBytes.size <= maxBytes) return text
            var end = maxBytes
            // Walk back past any incomplete multi-byte UTF-8 sequence at the cut point.
            while (end > 0 && (rawBytes[end].toInt() and 0xC0) == 0x80) {
                end--
            }
            return String(rawBytes, 0, end, Charsets.UTF_8)
        }

        internal fun utf8Size(text: String): Int = text.toByteArray(Charsets.UTF_8).size

        private fun truncateSuffixUtf8Raw(rawBytes: ByteArray, maxBytes: Int): String {
            if (maxBytes <= 0 || rawBytes.isEmpty()) return ""
            var start = (rawBytes.size - maxBytes).coerceAtLeast(0)
            while (start < rawBytes.size && (rawBytes[start].toInt() and 0xC0) == 0x80) {
                start++
            }
            return String(rawBytes, start, rawBytes.size - start, Charsets.UTF_8)
        }

        private fun ensureTrailingNewline(text: String): String =
            if (text.isEmpty() || text.endsWith('\n')) text else "$text\n"

        private fun collapseSingleLine(text: String): String =
            text.replace(Regex("\\s+"), " ").trim()

        private fun windowMinutesLabel(windowMs: Long): String {
            val mins = (windowMs / 60_000L).coerceAtLeast(1L)
            return "${mins}m"
        }

        private fun formatUptime(uptimeMs: Long): String {
            val totalSec = (uptimeMs.coerceAtLeast(0L)) / 1000L
            val h = totalSec / 3600L
            val m = (totalSec % 3600L) / 60L
            val s = totalSec % 60L
            return if (h > 0L) "${h}h${m}m${s}s" else "${m}m${s}s"
        }
    }
}
