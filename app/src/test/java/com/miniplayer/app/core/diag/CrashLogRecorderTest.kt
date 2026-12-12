package com.miniplayer.app.core.diag

import java.io.File
import java.time.ZoneOffset
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class CrashLogRecorderTest {

    @get:Rule
    val tempFolder = TemporaryFolder()

    private val baseMs = 1_795_655_112_345L

    @Test
    fun `zero disk writes occur when no crash happens`() {
        val filesDir = tempFolder.newFolder("files")
        val crashFile = CrashLogRecorder.crashFileIn(filesDir)

        // Creating handler and reading non-existent crash must never create directory or file.
        CrashLogRecorder.createHandler(
            crashFile = crashFile,
            recentLinesProvider = { emptyList() },
            previousHandler = null,
            clock = { baseMs },
            zone = { ZoneOffset.UTC },
        )
        assertNull(CrashLogRecorder.readRecentCrash(crashFile, nowMs = baseMs))
        assertFalse("diag dir must not exist without crash", crashFile.parentFile!!.exists())
        assertFalse("last_crash.txt must not exist without crash", crashFile.exists())
    }

    @Test
    fun `uncaught exception writes redacted crash file capped at 32 KiB and chains previous handler`() {
        val filesDir = tempFolder.newFolder("files_crash")
        val crashFile = CrashLogRecorder.crashFileIn(filesDir)
        var chainedThread: String? = null
        var chainedThrowable: Throwable? = null

        val ringLines = (0 until 60).map { i ->
            "2026-11-26T01:05:12.000+00:00 [APP] line-$i pass=Secret$i " + "x".repeat(400)
        }
        val handler = CrashLogRecorder.createHandler(
            crashFile = crashFile,
            recentLinesProvider = { ringLines },
            previousHandler = Thread.UncaughtExceptionHandler { t, e ->
                chainedThread = t.name
                chainedThrowable = e
            },
            clock = { baseMs },
            zone = { ZoneOffset.UTC },
        )

        val boom = IllegalStateException("Auth failed Bearer superSecretToken1234567890")
        handler.uncaughtException(Thread("worker-7"), boom)

        // Chained previous handler MUST always be invoked.
        assertEquals("worker-7", chainedThread)
        assertEquals(boom, chainedThrowable)

        assertTrue(crashFile.isFile)
        val rawBytes = crashFile.readBytes()
        assertTrue("Crash file must be <= 32 KiB, got ${rawBytes.size}", rawBytes.size <= CrashLogRecorder.MAX_CRASH_BYTES)
        val content = rawBytes.toString(Charsets.UTF_8)
        assertTrue(content.contains("IllegalStateException"))
        assertTrue(content.contains("Bearer <redacted>"))
        assertFalse(content.contains("superSecretToken1234567890"))
        assertFalse(content.contains("Secret59"))
        assertTrue(content.contains("line-59"))
        // Only last 40 ring entries considered -> line-0 should never appear.
        assertFalse(content.contains("line-0 "))
    }

    @Test
    fun `readRecentCrash honors 30 minute inclusion window and lazily deletes stale files over 24h`() {
        val filesDir = tempFolder.newFolder("files_age")
        val crashFile = CrashLogRecorder.crashFileIn(filesDir)
        CrashLogRecorder.recordCrash(
            crashFile = crashFile,
            threadName = "main",
            throwable = RuntimeException("boom pass=12345"),
            recentLines = listOf("2026-11-26T01:05:00.000+00:00 [APP] before crash"),
            epochMs = baseMs,
            zone = ZoneOffset.UTC,
        )
        assertTrue(crashFile.setLastModified(baseMs))

        // 29 minutes later -> included.
        val included = CrashLogRecorder.readRecentCrash(crashFile, nowMs = baseMs + 29L * 60L * 1000L)
        assertNotNull(included)
        assertTrue(included!!.contains("pass=<redacted>"))
        assertFalse(included.contains("12345"))

        // 31 minutes later -> excluded, but file still retained until 24h.
        assertNull(CrashLogRecorder.readRecentCrash(crashFile, nowMs = baseMs + 31L * 60L * 1000L))
        assertTrue(crashFile.exists())

        // 25 hours later -> lazily deleted.
        assertNull(CrashLogRecorder.readRecentCrash(crashFile, nowMs = baseMs + 25L * 60L * 60L * 1000L))
        assertFalse(crashFile.exists())
    }
}
