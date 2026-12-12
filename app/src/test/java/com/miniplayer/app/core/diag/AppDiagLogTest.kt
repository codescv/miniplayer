package com.miniplayer.app.core.diag

import java.io.File
import java.time.ZoneId
import java.time.ZoneOffset
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class AppDiagLogTest {

    // 2026-11-26T01:05:12.345Z
    private val baseMs = 1_795_655_112_345L

    @Test
    fun `timestamps use explicit numeric offset and lines sanitize tag newlines and redact before truncating`() {
        assertEquals("2026-11-26T09:05:12.345+08:00", AppDiagLog.formatTimestamp(baseMs, ZoneOffset.ofHours(8)))
        assertEquals("2026-11-26T01:05:12.345+00:00", AppDiagLog.formatTimestamp(baseMs, ZoneOffset.UTC))
        assertEquals("2026-11-25T20:05:12.345-05:00", AppDiagLog.formatTimestamp(baseMs, ZoneId.of("America/New_York")))
        assertEquals("2026-11-26T06:35:12.345+05:30", AppDiagLog.formatTimestamp(baseMs, ZoneId.of("Asia/Kolkata")))

        val formatted = AppDiagLog.formatLine(baseMs, ZoneOffset.ofHours(8), "lan!", "pin=9876\nline2\r\nline3")
        assertEquals("2026-11-26T09:05:12.345+08:00 [LAN] pin=<redacted>\\nline2\\nline3", formatted)

        val fallbackTag = AppDiagLog.formatLine(baseMs, ZoneOffset.UTC, "!!!", "hello")
        assertTrue(fallbackTag.contains(" [APP] hello"))

        // Secret straddling the 4000-char boundary must still be fully redacted.
        val straddle = "a".repeat(AppDiagLog.MAX_MESSAGE_CHARS - 8) + " password=TopSecretValue99 tail"
        val truncated = AppDiagLog.formatLine(baseMs, ZoneOffset.UTC, "APP", straddle)
        assertFalse(truncated.contains("TopSecret"))
        assertTrue(truncated.contains("…(+"))

        // Multi-line secrets at start of subsequent lines must be redacted before newline escaping.
        val syntheticKey = "AI" + "za" + "SyFormatLineTestKey0123456789abcdef"
        val multi = "err\npassword=nlPw\nBearer abcdefghijkl\nBasic dXNlcjpwYXNz\ntoken=nlTok12345\nhttps://u:pw@dav.example.org\n$syntheticKey"
        val formattedMulti = AppDiagLog.formatLine(baseMs, ZoneOffset.UTC, "APP", multi)
        assertFalse(formattedMulti.contains("nlPw"))
        assertFalse(formattedMulti.contains("abcdefghijkl"))
        assertFalse(formattedMulti.contains("dXNlcjpwYXNz"))
        assertFalse(formattedMulti.contains("nlTok12345"))
        assertFalse(formattedMulti.contains(":pw@"))
        assertFalse(formattedMulti.contains(syntheticKey))
        assertTrue(formattedMulti.contains("password=<redacted>\\nBearer <redacted>\\nBasic <redacted>\\ntoken=nlTo…\\nhttps://u:<redacted>@dav.example.org\\n<redacted>"))
    }

    @Test
    fun `ring buffer enforces both 2000 entry cap and 256 KiB byte cap by evicting oldest`() {
        var now = baseMs
        val log = AppDiagLog(clock = { now }, zone = { ZoneOffset.UTC })

        // 5000 small entries -> capped at 2000 entries, oldest evicted.
        repeat(5_000) { i ->
            now = baseMs + i
            log.record("PLAYBACK", "event-$i")
        }
        val statsAfterCount = log.stats()
        assertEquals(AppDiagLog.DEFAULT_MAX_ENTRIES, statsAfterCount.entryCount)
        assertEquals(3_000L, statsAfterCount.droppedCount)
        assertTrue(statsAfterCount.totalBytes <= AppDiagLog.DEFAULT_MAX_BYTES)
        val snap = log.snapshotRecent(windowMs = 600_000L, nowMs = now)
        assertTrue(snap.first().endsWith("event-3000"))
        assertTrue(snap.last().endsWith("event-4999"))

        // >512 KiB payload -> capped at <= 256 KiB UTF-8.
        val bigLog = AppDiagLog(clock = { now }, zone = { ZoneOffset.UTC })
        val chunk = "x".repeat(1000)
        repeat(600) { i ->
            now = baseMs + i
            bigLog.record("SCAN", "item=$i $chunk")
        }
        val bigStats = bigLog.stats()
        assertTrue("Expected totalBytes <= 256 KiB, got ${bigStats.totalBytes}", bigStats.totalBytes <= AppDiagLog.DEFAULT_MAX_BYTES)
        assertTrue(bigStats.entryCount <= AppDiagLog.DEFAULT_MAX_ENTRIES)
        assertTrue(bigStats.droppedCount > 0L)
        assertTrue(bigLog.snapshotLast(1).first().contains("item=599"))
    }

    @Test
    fun `export enforces 10 minute window includes self-identifying header crash and newest-preserving 192 KiB cap`() {
        var now = baseMs
        val log = AppDiagLog(clock = { now }, zone = { ZoneOffset.ofHours(8) })

        // Old entry: 15 minutes before export time -> MUST be excluded.
        now = baseMs - 900_000L
        log.record("APP", "old-event-should-not-appear")

        // Recent entries within 10 min -> included.
        for (i in 0 until 1_200) {
            now = baseMs - 100_000L + i * 50L
            log.record("PLAYBACK", "recent-line-%04d %s".format(i, "y".repeat(150)))
        }

        val bigSystemLogs = (0 until 500).map { i ->
            "11-26 09:05:10.000  1000  1000 I MiniPlayer: sys-line-%04d %s".format(i, "z".repeat(180))
        }
        val crash = "# Crash captured: 2026-11-26T09:01:00.000+08:00\njava.lang.IllegalStateException: pass=CrashSecret\n"

        val exported = log.exportRecentFeedbackLog(
            context = FeedbackLogContext(
                subject = "play: [v1.0.19] Loop jitter on FLAC",
                userTitle = "Loop jitter on FLAC",
                userDescription = "Happens when speed=0.75x and pin=1234",
                appVersion = "1.0.19",
                versionCode = 10019,
                osVersion = "Android 15 (SDK 35)",
                deviceModel = "Pixel 9",
                localeTag = "en",
                uptimeMs = 125_000L,
                stateSnapshotLines = listOf("roots=2 items=48"),
            ),
            previousCrash = crash,
            systemLogLines = bigSystemLogs,
            nowMs = baseMs,
            exportZone = ZoneOffset.ofHours(8),
        )

        val utf8Len = exported.toByteArray(Charsets.UTF_8).size
        assertTrue("Export exceeded 192 KiB: $utf8Len bytes", utf8Len <= AppDiagLog.MAX_EXPORT_BYTES)
        assertTrue(exported.startsWith("# MiniPlayer Diagnostic Log\n"))
        assertTrue(exported.contains("Subject: play: [v1.0.19] Loop jitter on FLAC\n"))
        assertTrue(exported.contains("Project: play\n"))
        assertTrue(exported.contains("User Title: Loop jitter on FLAC\n"))
        assertTrue(exported.contains("pin=<redacted>"))
        assertFalse(exported.contains("1234"))
        assertFalse(exported.contains("CrashSecret"))
        assertFalse(exported.contains("old-event-should-not-appear"))
        assertTrue(exported.contains("[PREVIOUS CRASH]\n"))
        assertTrue(exported.contains("[APP RING BUFFER — last 10m]\n"))
        assertTrue(exported.contains("[SYSTEM LOG — last 10m]\n"))
        // Newest-preserving truncation keeps the very latest lines and inserts the marker.
        assertTrue(exported.contains("# … truncated "))
        assertTrue(exported.contains("recent-line-1199"))
        assertTrue(exported.contains("sys-line-0499"))
    }

    @Test
    fun `truncateNewestUtf8 preserves clean utf8 boundaries for CJK and emoji`() {
        val body = "😀中文测试".repeat(500)
        val out = AppDiagLog.truncateNewestUtf8(body, 200)
        assertTrue(out.toByteArray(Charsets.UTF_8).size <= 200)
        assertFalse(out.contains('\uFFFD'))
        val tail = out.substringAfter("earlier bytes …\n")
        assertFalse(Character.isLowSurrogate(tail.first()))
    }

    @Test
    fun `exportFileName uses local stamp and core diag package has zero Android imports`() {
        assertEquals(
            "miniplayer-android-diag-20261126-090512.txt",
            AppDiagLog.exportFileName(baseMs, ZoneOffset.ofHours(8)),
        )

        var dir: File? = File(System.getProperty("user.dir") ?: ".").canonicalFile
        while (dir != null && !(File(dir, "settings.gradle.kts").isFile && File(dir, "app").isDirectory)) {
            dir = dir.parentFile
        }
        val diagDir = File(checkNotNull(dir), "app/src/main/java/com/miniplayer/app/core/diag")
        assertTrue(diagDir.isDirectory)
        val forbidden = Regex("""^\s*import\s+(android|androidx|dalvik)\.""")
        val hits = diagDir.walkTopDown()
            .filter { it.isFile && it.extension == "kt" }
            .flatMap { f -> f.readLines().filter { forbidden.containsMatchIn(it) }.map { "${f.name}: $it" } }
            .toList()
        assertTrue("core/diag must stay pure JVM: $hits", hits.isEmpty())
    }
}
