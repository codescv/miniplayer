package com.miniplayer.app.core.diag

/**
 * Unified secret redactor shared in contract across all Vibe mobile targets.
 *
 * Redacts:
 * - Wi-Fi QR passphrases (`WIFI:...;P:<secret>;`)
 * - URL embedded credentials (`https://user:<secret>@host`, `ftp://`, `webdav://`, `ws://`, etc.)
 * - `Authorization: Bearer/Basic ...` headers and standalone `Bearer`/`Basic` tokens
 * - JSON / key-value / header secrets (`password`, `pass`, `pwd`, `passphrase`, `psk`, `secret`,
 *   `client_secret`, `access_token`, `refresh_token`, `id_token`, `api_key`, `apikey`,
 *   `x-api-key`, `x-goog-api-key`, `pin`, and prefixed variants such as `ftp_password`)
 * - URL query parameter secrets (`?key=`, `&code=`, `&api_key=`, `&access_token=`, etc.)
 * - Standalone Google API keys (`AIza...`)
 * - Session / announce tokens (`tok`, `token`) truncated to a 4-char prefix + `…`
 *
 * Invariant: strictly idempotent — `redact(redact(x)) == redact(x)`.
 * Pure JVM (zero Android imports).
 */
object DiagnosticLogRedactor {
    const val REDACTED = "<redacted>"
    const val ELLIPSIS = "\u2026"
    const val TOKEN_PREFIX_CHARS = 4

    private const val REDACTED_LITERAL = "<redacted>"

    private const val SECRET_KEY =
        "(?:[A-Za-z0-9]+[_-])*(?:pass|password|passwd|pwd|passphrase|psk|secret|client_secret|" +
            "access_token|refresh_token|id_token|api_key|api-key|apikey|" +
            "x_api_key|x-api-key|x_goog_api_key|x-goog-api-key|pin)"

    /** Unquoted value: stops at whitespace / `&;,"'()}]` and at an escaped newline (`\n`). */
    private const val VALUE = """(?:(?!\\n)[^\s&;,"'()}\]])+"""

    private const val TOKEN_KEY = "(?:tok|token)"

    private val wifiPassword = Regex(
        """(WIFI:(?:[A-Za-z]{1,8}:(?:\\.|[^;\\])*;)*?P:)(?:\\.|[^;\\])*""",
        RegexOption.IGNORE_CASE,
    )

    private val urlCredentials = Regex(
        """\b(https?|ftps?|webdavs?|wss?)://([^/\s:@]+):((?:(?!\\n)[^/\s@])+)@""",
        RegexOption.IGNORE_CASE,
    )

    private val authHeader = Regex(
        """\b(Authorization\s*:\s*)(Bearer|Basic)\s+(?!$REDACTED_LITERAL)$VALUE""",
        RegexOption.IGNORE_CASE,
    )

    private val jsonSecret = Regex(
        """("$SECRET_KEY"\s*:\s*)"(?:\\.|[^"\\])*"""",
        RegexOption.IGNORE_CASE,
    )

    private val querySecret = Regex(
        """(?<=[?&])(key|api_key|api-key|apikey|access_token|refresh_token|id_token|client_secret|password|passwd|pwd|secret|code)(\s*=\s*)(?!$REDACTED_LITERAL)$VALUE""",
        RegexOption.IGNORE_CASE,
    )

    private val kvSecret = Regex(
        """(?<![A-Za-z0-9_-])($SECRET_KEY)(\s*[=:]\s*)(?!$REDACTED_LITERAL)$VALUE""",
        RegexOption.IGNORE_CASE,
    )

    private val authScheme = Regex(
        """\b(Bearer|Basic)\s+(?!$REDACTED_LITERAL)[A-Za-z0-9._~+/=-]{8,}""",
        RegexOption.IGNORE_CASE,
    )

    private val googleApiKey = Regex(
        """(?<![A-Za-z0-9_-])AIza[0-9A-Za-z_-]{20,}""",
    )

    private val jsonToken = Regex(
        """("$TOKEN_KEY"\s*:\s*)"((?:\\.|[^"\\])*)"""",
        RegexOption.IGNORE_CASE,
    )

    private val kvToken = Regex(
        """(?<![A-Za-z0-9_\-])($TOKEN_KEY)(\s*=\s*)($VALUE)""",
        RegexOption.IGNORE_CASE,
    )

    fun redact(input: String): String {
        if (input.isEmpty()) return input
        var s = input
        s = wifiPassword.replace(s) { m -> m.groupValues[1] + REDACTED }
        s = urlCredentials.replace(s) { m -> "${m.groupValues[1]}://${m.groupValues[2]}:$REDACTED@" }
        s = authHeader.replace(s) { m -> "${m.groupValues[1]}${m.groupValues[2]} $REDACTED" }
        s = jsonSecret.replace(s) { m -> m.groupValues[1] + "\"" + REDACTED + "\"" }
        s = querySecret.replace(s) { m -> m.groupValues[1] + m.groupValues[2] + REDACTED }
        s = kvSecret.replace(s) { m -> m.groupValues[1] + m.groupValues[2] + REDACTED }
        s = authScheme.replace(s) { m -> m.groupValues[1] + " " + REDACTED }
        s = googleApiKey.replace(s, REDACTED)
        s = jsonToken.replace(s) { m -> m.groupValues[1] + "\"" + tokenPrefix(m.groupValues[2]) + "\"" }
        s = kvToken.replace(s) { m -> m.groupValues[1] + m.groupValues[2] + tokenPrefix(m.groupValues[3]) }
        return s
    }

    /**
     * `abcdef123` → `abcd…`; values of ≤4 chars collapse to `…`; empty stays empty.
     * Already-truncated values (`abcd…`) or `<redacted>` are returned unchanged.
     */
    fun tokenPrefix(token: String?): String {
        if (token.isNullOrEmpty()) return ""
        if (token == REDACTED) return token
        if (token.endsWith(ELLIPSIS) && token.length <= TOKEN_PREFIX_CHARS + ELLIPSIS.length) return token
        if (token.length <= TOKEN_PREFIX_CHARS) return ELLIPSIS
        return token.take(TOKEN_PREFIX_CHARS) + ELLIPSIS
    }
}
