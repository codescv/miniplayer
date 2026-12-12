package com.miniplayer.app.core.diag

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class DiagnosticLogRedactorTest {

    private fun r(s: String) = DiagnosticLogRedactor.redact(s)

    @Test
    fun `wifi qr passwords are redacted while keeping other fields intact`() {
        assertEquals(
            "WIFI:T:WPA;S:Studio_5G;P:<redacted>;;",
            r("WIFI:T:WPA;S:Studio_5G;P:hunter2pass;;"),
        )
        assertEquals(
            "WIFI:P:<redacted>;T:SAE;S:x;;",
            r("WIFI:P:se\\;cr\\:et;T:SAE;S:x;;"),
        )
        assertEquals(
            "WIFI:S:AP:1;P:<redacted>;;",
            r("WIFI:S:AP:1;P:zzz;;"),
        )
    }

    @Test
    fun `url embedded credentials are redacted across supported schemes`() {
        assertEquals(
            "sync https://alice:<redacted>@dav.example.org/music/index.json",
            r("sync https://alice:SuperSecret!42@dav.example.org/music/index.json"),
        )
        assertEquals(
            "ftp://bob:<redacted>@files.example.net/backup",
            r("ftp://bob:my_ftp_secret@files.example.net/backup"),
        )
        assertEquals(
            "webdavs://user:<redacted>@dav.example.org/dir wss://u:<redacted>@relay.example.net/ws",
            r("webdavs://user:pass1234@dav.example.org/dir wss://u:tok999@relay.example.net/ws"),
        )
    }

    @Test
    fun `authorization headers and standalone bearer or basic tokens are redacted`() {
        assertEquals(
            "Authorization: Bearer <redacted>",
            r("Authorization: Bearer abc123"),
        )
        assertEquals(
            "Authorization: Basic <redacted>",
            r("Authorization: Basic dXNlcjpwYXNz"),
        )
        assertEquals(
            "header Bearer <redacted> ok",
            r("header Bearer eyJhbGciOiJIUzI1NiJ9.payload.sig ok"),
        )
        assertEquals(
            "header Basic <redacted> ok",
            r("header Basic dXNlcjpzZWNyZXQ= ok"),
        )
        // Normal prose with short word stays untouched.
        assertEquals("Basic auth disabled", r("Basic auth disabled"))
    }

    @Test
    fun `json kv header query secrets and standalone google api keys are redacted`() {
        assertEquals(
            """{"pass":"<redacted>","webdav_password":"<redacted>","pin":"<redacted>"}""",
            r("""{"pass":"p@ss \"w0rd\"","webdav_password":"xyz","pin":"4321"}"""),
        )
        assertEquals(
            """{"access_token":"<redacted>","refresh_token":"<redacted>","id_token":"<redacted>","client_secret":"<redacted>","api_key":"<redacted>"}""",
            r("""{"access_token":"tok_1","refresh_token":"rt_2","id_token":"id_3","client_secret":"cs_4","api_key":"ak_5"}"""),
        )
        assertEquals(
            "ftp_password=<redacted> x-goog-api-key: <redacted> x-api-key: <redacted>",
            r("ftp_password=abc x-goog-api-key: secretKey99 x-api-key: otherKey88"),
        )
        assertEquals(
            "https://example.com/api?key=<redacted>&code=<redacted>&page=2",
            r("https://example.com/api?key=secretQueryKey&code=authCode999&page=2"),
        )
        // Construct synthetic API key dynamically to keep source free of literal secret patterns.
        val syntheticKey = "AI" + "za" + "0123456789abcdefghij0123456789abcde"
        assertEquals("failed key <redacted> done", r("failed key $syntheticKey done"))
        assertFalse(r("key=$syntheticKey").contains(syntheticKey))

        // Non-secret keys must remain intact.
        assertEquals("bypass=1 passive=true pinned=true key=album_42 code=200", r("bypass=1 passive=true pinned=true key=album_42 code=200"))
    }

    @Test
    fun `session tokens keep four char prefix and ellipsis`() {
        val tok = "0123456789abcdef0123456789abcdef"
        assertEquals("""{"tok":"0123…","token":"abcd…"}""", r("""{"tok":"$tok","token":"abcdefgh"}"""))
        assertEquals("tok=0123… token=abcd… short=ok", r("tok=$tok token=abcdefgh short=ok"))
        assertEquals("tok=…", r("tok=abcd"))
        assertEquals("access_token=<redacted>", r("access_token=abcdefgh"))
    }

    @Test
    fun `redaction is strictly idempotent across all pattern classes`() {
        val syntheticKey = "AI" + "za" + "ABCDEFGHIJ0123456789klmnopqrstuvwx"
        val samples = listOf(
            "WIFI:T:WPA;S:s;P:secret;;",
            "https://alice:pw123@dav.example.org/p?key=k99&code=c88&tok=0123456789",
            "Authorization: Bearer short1 Authorization: Basic dXNlcjpwYXNz",
            "Bearer eyJhbGciOiJIUzI1NiJ9.abc.def",
            """{"password":"x","api_key":"y","x_goog_api_key":"z","tok":"0123456789","token":"abc"}""",
            "x-goog-api-key: mysecret x-api-key: mysecret2 ftp_password=abc pin=1234 $syntheticKey",
            "plain text status=ok bpm=128",
        )
        for (sample in samples) {
            val once = r(sample)
            val twice = r(once)
            assertEquals("Expected idempotent redaction for: $sample", once, twice)
        }
        assertTrue(r("").isEmpty())
    }

    @Test
    fun `multiline and escaped newline secrets at line start are redacted across all classes`() {
        val syntheticKey = "AI" + "za" + "SyMultiLineTestKey0123456789abcdefg"
        val rawCases = listOf(
            "err\npassword=nlPw" to "err\npassword=<redacted>",
            "err\nBearer abcdefghijkl" to "err\nBearer <redacted>",
            "err\nBasic dXNlcjpwYXNz" to "err\nBasic <redacted>",
            "err\nAuthorization: Bearer short1" to "err\nAuthorization: Bearer <redacted>",
            "err\ntoken=nlTok12345" to "err\ntoken=nlTo…",
            "err\nhttps://u:pw@dav.example.org/x" to "err\nhttps://u:<redacted>@dav.example.org/x",
            "err\n$syntheticKey" to "err\n<redacted>",
        )
        for ((input, expected) in rawCases) {
            assertEquals("Raw multiline leak on: $input", expected, r(input))
            assertEquals("Idempotency failed on: $input", expected, r(expected))

            // Also verify already-escaped `\n` single-line text passed directly to redact().
            val escapedIn = input.replace("\n", "\\n")
            val escapedExpected = expected.replace("\n", "\\n")
            assertEquals("Escaped-newline leak on: $escapedIn", escapedExpected, r(escapedIn))
            assertEquals("Escaped-newline idempotency failed on: $escapedIn", escapedExpected, r(escapedExpected))
        }
    }

    @Test
    fun `long 5000 char json wifi and kv secrets redact without stack overflow`() {
        val big = "s".repeat(5_000)
        assertEquals("""{"password":"<redacted>"}""", r("""{"password":"$big"}"""))
        assertEquals("WIFI:T:WPA;S:Net;P:<redacted>;;", r("WIFI:T:WPA;S:Net;P:$big;;"))
        assertEquals("""{"token":"ssss…"}""", r("""{"token":"$big"}"""))
        assertEquals("password=<redacted> ok", r("password=$big ok"))
        assertEquals("""password="<redacted>" api_key='<redacted>' secret: '<redacted>' token='0123…'""",
            r("""password="hunter2" api_key='AKEY9999' secret: 'abc123' token='0123456789'"""))
    }
}
