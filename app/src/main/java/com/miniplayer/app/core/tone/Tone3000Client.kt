package com.miniplayer.app.core.tone

import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.URI
import java.net.URL
import java.net.URLDecoder
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64
import java.util.Locale
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.intOrNull

// MARK: - PKCE & OAuth Types

data class Tone3000PKCEPair(
    val verifier: String,
    val challenge: String,
    val state: String,
) {
    companion object {
        private val secureRandom = SecureRandom()

        fun generate(): Tone3000PKCEPair {
            val verifier = randomBase64Url(32)
            val challenge = sha256Base64Url(verifier)
            val state = randomBase64Url(16)
            return Tone3000PKCEPair(verifier = verifier, challenge = challenge, state = state)
        }

        fun sha256Base64Url(input: String): String {
            val digest = MessageDigest.getInstance("SHA-256").digest(input.toByteArray(Charsets.UTF_8))
            return base64Url(digest)
        }

        fun base64Url(data: ByteArray): String =
            Base64.getUrlEncoder().withoutPadding().encodeToString(data)

        private fun randomBase64Url(byteCount: Int): String {
            val bytes = ByteArray(byteCount)
            secureRandom.nextBytes(bytes)
            return base64Url(bytes)
        }
    }
}

data class Tone3000CallbackResult(
    val code: String,
    val state: String?,
    val selectedToneId: String?,
)

enum class Tone3000Feed(val wireName: String) {
    TRENDING("trending"),
    LATEST("latest"),
    FAVORITED("favorited"),
    DOWNLOADED("downloaded"),
}

enum class Tone3000GearFilter(val wireName: String) {
    ALL("all"),
    AMP("amp"),
    FULL_RIG("amp-cab"),
    PEDAL("pedal"),
    IR("ir"),
}

data class Tone3000ToneSummary(
    val id: String,
    val title: String,
    val creator: String,
    val gear: String,
    val description: String,
    val downloadsCount: Int,
    val favoritesCount: Int,
    val isIR: Boolean,
    val isFullRig: Boolean,
    val isPedal: Boolean,
    val modelsCount: Int,
    val images: List<String> = emptyList(),
    val creatorAvatarUrl: String? = null,
) {
    val primaryImageUrl: String?
        get() = images.firstOrNull { str ->
            runCatching { Tone3000Client.isAllowedHttpsUri(URI(str)) }.getOrDefault(false)
        }

    val inferredKind: ToneAssetKind
        get() = when {
            isIR -> ToneAssetKind.IR
            isPedal -> ToneAssetKind.PEDAL
            isFullRig -> ToneAssetKind.FULL_RIG
            else -> ToneAssetKind.AMP
        }
}

data class Tone3000ModelVariant(
    val id: String,
    val name: String,
    val sizeLabel: String,
    val architecture: String,
    val modelUrl: String,
    val fileExtension: String,
)

sealed class Tone3000Exception(message: String) : Exception(message) {
    class MissingPublishableKey :
        Tone3000Exception("Missing TONE3000 Publishable Key (t3k_pub_...).")

    class NotAuthenticated :
        Tone3000Exception("Please sign in to TONE3000 first.")

    class InvalidCallback(val detail: String) :
        Tone3000Exception("Invalid OAuth callback: $detail")

    class StateMismatch :
        Tone3000Exception("OAuth state mismatch — please try signing in again.")

    class HttpError(val code: Int, val body: String) :
        Tone3000Exception("TONE3000 HTTP $code: ${body.take(160)}")

    class DecodingError(val detail: String) :
        Tone3000Exception("Unexpected TONE3000 response: $detail")
}

internal typealias Tone3000HttpExecutor = (
    url: URI,
    method: String,
    headers: Map<String, String>,
    body: ByteArray?,
    maxBytes: Int,
) -> Pair<Int, ByteArray>

/**
 * Pure-JVM TONE3000 REST API v1 + OAuth 2.0 PKCE (S256) client.
 *
 * - Stores publishable key, OAuth tokens, PKCE verifier/state, and pending Web Picker tone ID in
 *   [ToneSecretStore] so OAuth flows survive Android Activity / process death.
 * - Strictly enforces HTTPS-only URLs and strips `Authorization` on any redirect leaving
 *   `*.tone3000.com`.
 * - Enforces 64 MB ceiling on model downloads and 8 MB ceiling on hardware photo downloads.
 */
class Tone3000Client internal constructor(
    private val secrets: ToneSecretStore = InMemoryToneSecretStore(),
    private val ioDispatcher: CoroutineDispatcher = Dispatchers.IO,
    private val userAgent: String = "MiniPlayer-Android/1.4.6",
    private val httpExecutor: Tone3000HttpExecutor? = null,
) {
    constructor(
        secrets: ToneSecretStore = InMemoryToneSecretStore(),
        ioDispatcher: CoroutineDispatcher = Dispatchers.IO,
        userAgent: String = "MiniPlayer-Android/1.4.6",
    ) : this(
        secrets = secrets,
        ioDispatcher = ioDispatcher,
        userAgent = userAgent,
        httpExecutor = null,
    )

    private data class ParsedTokenPayload(
        val accessToken: String,
        val refreshToken: String?,
        val expiresAtSec: Double?,
    )

    private class InFlightRefresh(
        val generation: Long,
        val deferred: CompletableDeferred<String>,
        @Volatile var job: Job? = null,
    )

    private sealed class RefreshPlan {
        data class UseToken(val token: String) : RefreshPlan()
        data class AwaitExisting(val deferred: CompletableDeferred<String>) : RefreshPlan()
        data class ExecuteNew(
            val entry: InFlightRefresh,
            val startedGen: Long,
            val clientId: String,
            val refreshToken: String,
        ) : RefreshPlan()
    }

    private val refreshLock = Any()
    private var authGeneration: Long = 0L
    private var signOutGeneration: Long = 0L
    private var inFlightRefresh: InFlightRefresh? = null

    // MARK: - Stored Credentials & Process-Death-Safe OAuth State

    var publishableKey: String
        get() = secrets.read(KEY_PUBLISHABLE).orEmpty()
        set(value) {
            val trimmed = value.trim()
            if (trimmed.isEmpty()) {
                secrets.delete(KEY_PUBLISHABLE)
            } else {
                secrets.write(KEY_PUBLISHABLE, trimmed)
            }
        }

    val isSignedIn: Boolean
        get() = synchronized(refreshLock) { !secrets.read(KEY_ACCESS_TOKEN).isNullOrEmpty() }

    var pendingWebSelectedToneId: String?
        get() = secrets.read(KEY_PENDING_WEB_TONE_ID).nonBlankOrNull()
        set(value) {
            val clean = value?.trim()?.takeIf { isValidToneId(it) }
            if (clean == null) {
                secrets.delete(KEY_PENDING_WEB_TONE_ID)
            } else {
                secrets.write(KEY_PENDING_WEB_TONE_ID, clean)
            }
        }

    fun savePendingPkce(pair: Tone3000PKCEPair) {
        synchronized(refreshLock) {
            secrets.write(KEY_PKCE_VERIFIER, pair.verifier)
            secrets.write(KEY_PKCE_CHALLENGE, pair.challenge)
            secrets.write(KEY_PKCE_STATE, pair.state)
        }
    }

    fun loadPendingPkce(): Tone3000PKCEPair? = synchronized(refreshLock) {
        val v = secrets.read(KEY_PKCE_VERIFIER).nonBlankOrNull() ?: return@synchronized null
        val c = secrets.read(KEY_PKCE_CHALLENGE).nonBlankOrNull() ?: Tone3000PKCEPair.sha256Base64Url(v)
        val s = secrets.read(KEY_PKCE_STATE).nonBlankOrNull() ?: return@synchronized null
        Tone3000PKCEPair(verifier = v, challenge = c, state = s)
    }

    fun clearPendingPkce() {
        synchronized(refreshLock) {
            clearPendingPkceLocked()
        }
    }

    fun signOut() {
        val stale = synchronized(refreshLock) {
            authGeneration += 1L
            signOutGeneration += 1L
            val active = inFlightRefresh
            inFlightRefresh = null
            deleteAuthTokensLocked()
            clearPendingPkceLocked()
            active
        }
        val cause = CancellationException("Signed out")
        stale?.deferred?.cancel(cause)
        stale?.job?.cancel(cause)
    }

    private fun deleteAuthTokensLocked() {
        secrets.delete(KEY_ACCESS_TOKEN)
        secrets.delete(KEY_REFRESH_TOKEN)
        secrets.delete(KEY_EXPIRES_AT)
    }

    private fun clearPendingPkceLocked() {
        secrets.delete(KEY_PKCE_VERIFIER)
        secrets.delete(KEY_PKCE_CHALLENGE)
        secrets.delete(KEY_PKCE_STATE)
    }

    // MARK: - OAuth 2.0 PKCE URLs & Exchange

    fun buildAuthorizeUrl(
        pkce: Tone3000PKCEPair,
        selectToneFlow: Boolean = false,
        format: String = "nam",
    ): URI {
        val clientId = publishableKey
        if (clientId.isEmpty()) throw Tone3000Exception.MissingPublishableKey()

        val pairs = mutableListOf(
            "client_id" to clientId,
            "redirect_uri" to REDIRECT_URI,
            "response_type" to "code",
            "code_challenge" to pkce.challenge,
            "code_challenge_method" to "S256",
            "state" to pkce.state,
        )
        if (selectToneFlow) {
            pairs.add("prompt" to "select_tone")
            pairs.add("format" to format)
        }
        val query = formUrlEncodedString(pairs)
        return URI("$BASE_URL/api/v1/oauth/authorize?$query")
    }

    suspend fun exchangeCodeForToken(code: String, pkce: Tone3000PKCEPair) = withContext(ioDispatcher) {
        val (clientId, startSignOutGen) = synchronized(refreshLock) {
            val id = secrets.read(KEY_PUBLISHABLE).orEmpty()
            if (id.isEmpty()) throw Tone3000Exception.MissingPublishableKey()
            id to signOutGeneration
        }

        val body = formUrlEncoded(
            listOf(
                "grant_type" to "authorization_code",
                "client_id" to clientId,
                "code" to code,
                "redirect_uri" to REDIRECT_URI,
                "code_verifier" to pkce.verifier,
            ),
        )
        val (status, respBytes) = performHttp(
            url = URI("$BASE_URL/api/v1/oauth/token"),
            method = "POST",
            headers = mapOf(
                "Content-Type" to "application/x-www-form-urlencoded",
                "User-Agent" to userAgent,
            ),
            body = body,
            maxBytes = MAX_JSON_BYTES,
        )
        if (status !in 200..299) {
            throw Tone3000Exception.HttpError(status, respBytes.toString(Charsets.UTF_8))
        }
        val parsed = parseTokenPayload(respBytes)
        val stale = synchronized(refreshLock) {
            if (signOutGeneration != startSignOutGen) {
                throw CancellationException("Signed out during token exchange")
            }
            authGeneration += 1L
            val active = inFlightRefresh
            inFlightRefresh = null
            writeTokenPayloadLocked(parsed, replaceExisting = true)
            active
        }
        val cause = CancellationException("Superseded by new sign-in")
        stale?.deferred?.cancel(cause)
        stale?.job?.cancel(cause)
    }

    suspend fun refreshTokenIfNeeded(): String {
        // Read credentials, capture generation, and coalesce concurrent refreshes atomically.
        val plan = synchronized(refreshLock) {
            val token = secrets.read(KEY_ACCESS_TOKEN).nonBlankOrNull()
                ?: throw Tone3000Exception.NotAuthenticated()
            val expSec = secrets.read(KEY_EXPIRES_AT)?.toDoubleOrNull()
            val nowSec = System.currentTimeMillis() / 1000.0
            if (expSec != null && nowSec < expSec - 60.0) {
                return@synchronized RefreshPlan.UseToken(token)
            }
            val refresh = secrets.read(KEY_REFRESH_TOKEN).nonBlankOrNull()
                ?: return@synchronized RefreshPlan.UseToken(token)
            val clientId = secrets.read(KEY_PUBLISHABLE).orEmpty()
            if (clientId.isEmpty()) return@synchronized RefreshPlan.UseToken(token)

            val existing = inFlightRefresh
            if (existing != null && existing.generation == authGeneration) {
                RefreshPlan.AwaitExisting(existing.deferred)
            } else {
                val startedGen = authGeneration
                val created = InFlightRefresh(
                    generation = startedGen,
                    deferred = CompletableDeferred(),
                )
                inFlightRefresh = created
                RefreshPlan.ExecuteNew(
                    entry = created,
                    startedGen = startedGen,
                    clientId = clientId,
                    refreshToken = refresh,
                )
            }
        }

        return when (plan) {
            is RefreshPlan.UseToken -> plan.token
            is RefreshPlan.AwaitExisting -> plan.deferred.await()
            is RefreshPlan.ExecuteNew -> {
                val entry = plan.entry
                try {
                    val fresh = coroutineScope {
                        val job = async(ioDispatcher) {
                            val body = formUrlEncoded(
                                listOf(
                                    "grant_type" to "refresh_token",
                                    "client_id" to plan.clientId,
                                    "refresh_token" to plan.refreshToken,
                                ),
                            )
                            val (status, respBytes) = performHttp(
                                url = URI("$BASE_URL/api/v1/oauth/token"),
                                method = "POST",
                                headers = mapOf(
                                    "Content-Type" to "application/x-www-form-urlencoded",
                                    "User-Agent" to userAgent,
                                ),
                                body = body,
                                maxBytes = MAX_JSON_BYTES,
                            )
                            when {
                                status in 200..299 -> {
                                    val parsed = parseTokenPayload(respBytes)
                                    synchronized(refreshLock) {
                                        if (authGeneration != plan.startedGen) {
                                            throw CancellationException("Auth session changed during token refresh")
                                        }
                                        writeTokenPayloadLocked(parsed, replaceExisting = false)
                                        parsed.accessToken
                                    }
                                }
                                status == 400 || status == 401 -> {
                                    val clearedCurrentSession = synchronized(refreshLock) {
                                        if (authGeneration != plan.startedGen) {
                                            false
                                        } else {
                                            authGeneration += 1L
                                            if (inFlightRefresh === entry) inFlightRefresh = null
                                            // Clear only auth tokens; preserve pending browser OAuth PKCE.
                                            deleteAuthTokensLocked()
                                            true
                                        }
                                    }
                                    if (clearedCurrentSession) {
                                        throw Tone3000Exception.NotAuthenticated()
                                    } else {
                                        throw CancellationException("Auth session changed during token refresh")
                                    }
                                }
                                else -> throw Tone3000Exception.HttpError(
                                    status,
                                    respBytes.toString(Charsets.UTF_8),
                                )
                            }
                        }
                        val stillActive = synchronized(refreshLock) {
                            if (inFlightRefresh === entry) {
                                entry.job = job
                                true
                            } else {
                                false
                            }
                        }
                        if (!stillActive) {
                            job.cancel(CancellationException("Auth session changed"))
                        }
                        job.await()
                    }
                    entry.deferred.complete(fresh)
                    fresh
                } catch (t: Throwable) {
                    entry.deferred.completeExceptionally(t)
                    throw t
                } finally {
                    synchronized(refreshLock) {
                        if (inFlightRefresh === entry) inFlightRefresh = null
                    }
                }
            }
        }
    }

    // MARK: - REST Queries

    suspend fun fetchTones(
        feed: Tone3000Feed,
        query: String = "",
        gear: Tone3000GearFilter = Tone3000GearFilter.ALL,
        page: Int = 1,
    ): List<Tone3000ToneSummary> = withContext(ioDispatcher) {
        val token = refreshTokenIfNeeded()
        val uri = buildTonesRequestUrl(feed = feed, query = query, gear = gear, page = page)
        val (status, bytes) = performHttp(
            url = uri,
            method = "GET",
            headers = mapOf(
                "Authorization" to "Bearer $token",
                "User-Agent" to userAgent,
            ),
            maxBytes = MAX_JSON_BYTES,
        )
        if (status !in 200..299) {
            throw Tone3000Exception.HttpError(status, bytes.toString(Charsets.UTF_8))
        }
        decodeToneList(bytes)
    }

    suspend fun fetchToneDetail(id: String): Tone3000ToneSummary = withContext(ioDispatcher) {
        if (!isValidToneId(id)) {
            throw Tone3000Exception.InvalidCallback("Invalid tone ID")
        }
        val token = refreshTokenIfNeeded()
        val uri = URI("$BASE_URL/api/v1/tones/$id")
        val (status, bytes) = performHttp(
            url = uri,
            method = "GET",
            headers = mapOf(
                "Authorization" to "Bearer $token",
                "User-Agent" to userAgent,
            ),
            maxBytes = MAX_JSON_BYTES,
        )
        if (status !in 200..299) {
            throw Tone3000Exception.HttpError(status, bytes.toString(Charsets.UTF_8))
        }
        val root = parseJsonObject(bytes)
            ?: throw Tone3000Exception.DecodingError("Expected JSON object")
        val payload = (root["tone"] as? JsonObject) ?: (root["data"] as? JsonObject) ?: root
        parseToneObject(payload) ?: throw Tone3000Exception.DecodingError("Missing tone fields")
    }

    suspend fun fetchModels(toneId: String): List<Tone3000ModelVariant> = withContext(ioDispatcher) {
        if (!isValidToneId(toneId)) {
            throw Tone3000Exception.InvalidCallback("Invalid tone ID")
        }
        val token = refreshTokenIfNeeded()
        val uri = URI("$BASE_URL/api/v1/models?tone_id=${percentEncodeRfc3986(toneId)}")
        val (status, bytes) = performHttp(
            url = uri,
            method = "GET",
            headers = mapOf(
                "Authorization" to "Bearer $token",
                "User-Agent" to userAgent,
            ),
            maxBytes = MAX_JSON_BYTES,
        )
        if (status !in 200..299) {
            throw Tone3000Exception.HttpError(status, bytes.toString(Charsets.UTF_8))
        }
        decodeModelList(bytes)
    }

    suspend fun downloadModelData(variant: Tone3000ModelVariant): ByteArray = withContext(ioDispatcher) {
        val uri = runCatching { URI(variant.modelUrl) }.getOrNull()
            ?: throw Tone3000Exception.InvalidCallback("Malformed model download URL")
        if (!isAllowedHttpsUri(uri)) {
            throw Tone3000Exception.InvalidCallback("Model download URL must use HTTPS")
        }
        val headers = LinkedHashMap<String, String>()
        headers["User-Agent"] = userAgent
        if (isTrustedTone3000Host(uri)) {
            runCatching { refreshTokenIfNeeded() }.getOrNull()?.let { token ->
                headers["Authorization"] = "Bearer $token"
            }
        }
        val (status, bytes) = performHttp(
            url = uri,
            method = "GET",
            headers = headers,
            maxBytes = MAX_MODEL_BYTES,
        )
        if (status !in 200..299) {
            throw Tone3000Exception.HttpError(status, "Download failed")
        }
        bytes
    }

    suspend fun downloadImageData(imageUrl: String): ByteArray = withContext(ioDispatcher) {
        val uri = runCatching { URI(imageUrl) }.getOrNull()
            ?: throw Tone3000Exception.InvalidCallback("Malformed image URL")
        if (!isAllowedHttpsUri(uri)) {
            throw Tone3000Exception.InvalidCallback("Image URL must use HTTPS")
        }
        val (status, bytes) = performHttp(
            url = uri,
            method = "GET",
            headers = mapOf("User-Agent" to userAgent),
            maxBytes = MAX_IMAGE_BYTES,
        )
        if (status !in 200..299) {
            throw Tone3000Exception.HttpError(status, "Image download failed")
        }
        bytes
    }

    // MARK: - HTTPS-Only Redirect-Safe HTTP Executor

    private fun performHttp(
        url: URI,
        method: String,
        headers: Map<String, String>,
        body: ByteArray? = null,
        maxBytes: Int,
    ): Pair<Int, ByteArray> = httpExecutor?.invoke(url, method, headers, body, maxBytes)
        ?: executeHttp(url, method, headers, body, maxBytes)

    private fun executeHttp(
        url: URI,
        method: String,
        headers: Map<String, String>,
        body: ByteArray? = null,
        maxBytes: Int,
    ): Pair<Int, ByteArray> {
        var currentUri = url
        var currentHeaders = headers.toMutableMap()
        var currentMethod = method
        var currentBody = body

        for (hop in 0..MAX_REDIRECT_HOPS) {
            if (!isAllowedHttpsUri(currentUri)) {
                throw Tone3000Exception.InvalidCallback("Redirected to non-HTTPS URL")
            }
            val conn = (URL(currentUri.toString()).openConnection() as HttpURLConnection).apply {
                instanceFollowRedirects = false
                requestMethod = currentMethod
                connectTimeout = 15_000
                readTimeout = 30_000
                doInput = true
                for ((k, v) in currentHeaders) {
                    setRequestProperty(k, v)
                }
                if (currentBody != null) {
                    doOutput = true
                    setFixedLengthStreamingMode(currentBody.size)
                }
            }
            try {
                if (currentBody != null) {
                    conn.outputStream.use { it.write(currentBody) }
                }
                val status = conn.responseCode
                if (status in listOf(301, 302, 303, 307, 308)) {
                    val loc = conn.getHeaderField("Location").nonBlankOrNull()
                        ?: throw Tone3000Exception.HttpError(status, "Redirect without Location")
                    val nextUri = currentUri.resolve(loc)
                    if (!isAllowedHttpsUri(nextUri)) {
                        throw Tone3000Exception.InvalidCallback("Redirected to non-HTTPS URL")
                    }
                    // Strip Authorization whenever redirecting off *.tone3000.com
                    if (!isTrustedTone3000Host(nextUri)) {
                        currentHeaders.remove("Authorization")
                    }
                    if (status == 303) {
                        currentMethod = "GET"
                        currentBody = null
                        currentHeaders.remove("Content-Type")
                    }
                    currentUri = nextUri
                    continue
                }

                val contentLength = conn.contentLengthLong
                if (contentLength > maxBytes.toLong()) {
                    throw Tone3000Exception.DecodingError("Response exceeds ${maxBytes / (1024 * 1024)} MB limit")
                }
                val stream = if (status in 200..299) conn.inputStream else (conn.errorStream ?: conn.inputStream)
                val out = ByteArrayOutputStream(
                    if (contentLength > 0) minOf(maxBytes, contentLength.toInt()) else 4096,
                )
                if (stream != null) {
                    stream.use { input ->
                        val buf = ByteArray(16 * 1024)
                        while (true) {
                            val n = input.read(buf)
                            if (n < 0) break
                            if (out.size() + n > maxBytes) {
                                throw Tone3000Exception.DecodingError(
                                    "Response exceeds ${maxBytes / (1024 * 1024)} MB limit",
                                )
                            }
                            out.write(buf, 0, n)
                        }
                    }
                }
                return status to out.toByteArray()
            } finally {
                conn.disconnect()
            }
        }
        throw Tone3000Exception.HttpError(0, "Too many redirects")
    }

    private fun parseTokenPayload(data: ByteArray): ParsedTokenPayload {
        val obj = parseJsonObject(data)
            ?: throw Tone3000Exception.DecodingError("Token payload is not a JSON object")
        val access = (obj["access_token"] as? JsonPrimitive)?.contentOrNull.nonBlankOrNull()
            ?: throw Tone3000Exception.DecodingError("Token payload missing access_token")
        val refresh = (obj["refresh_token"] as? JsonPrimitive)?.contentOrNull.nonBlankOrNull()
        val expiresIn = (obj["expires_in"] as? JsonPrimitive)?.doubleOrNull
        val expSec = if (expiresIn != null && expiresIn.isFinite() && expiresIn > 0.0) {
            System.currentTimeMillis() / 1000.0 + expiresIn
        } else {
            null
        }
        return ParsedTokenPayload(
            accessToken = access,
            refreshToken = refresh,
            expiresAtSec = expSec,
        )
    }

    private fun writeTokenPayloadLocked(payload: ParsedTokenPayload, replaceExisting: Boolean) {
        secrets.write(KEY_ACCESS_TOKEN, payload.accessToken)
        if (payload.refreshToken != null) {
            secrets.write(KEY_REFRESH_TOKEN, payload.refreshToken)
        } else if (replaceExisting) {
            secrets.delete(KEY_REFRESH_TOKEN)
        }
        if (payload.expiresAtSec != null) {
            secrets.write(KEY_EXPIRES_AT, payload.expiresAtSec.toString())
        } else if (replaceExisting) {
            secrets.delete(KEY_EXPIRES_AT)
        }
    }

    companion object {
        const val BASE_URL = "https://www.tone3000.com"
        const val REDIRECT_URI = "miniplayer://oauth/tone3000"
        const val CALLBACK_SCHEME = "miniplayer"

        private const val KEY_PUBLISHABLE = "publishable_key"
        private const val KEY_ACCESS_TOKEN = "access_token"
        private const val KEY_REFRESH_TOKEN = "refresh_token"
        private const val KEY_EXPIRES_AT = "expires_at"
        private const val KEY_PKCE_VERIFIER = "pkce_verifier"
        private const val KEY_PKCE_CHALLENGE = "pkce_challenge"
        private const val KEY_PKCE_STATE = "pkce_state"
        private const val KEY_PENDING_WEB_TONE_ID = "pending_web_selected_tone_id"

        private const val MAX_REDIRECT_HOPS = 5
        private const val MAX_JSON_BYTES = 8 * 1024 * 1024
        private const val MAX_MODEL_BYTES = 64 * 1024 * 1024
        private const val MAX_IMAGE_BYTES = 8 * 1024 * 1024

        private val json = Json { ignoreUnknownKeys = true }

        fun parseCallbackUrl(url: URI, expectedState: String): Tone3000CallbackResult {
            if (!url.scheme.equals(CALLBACK_SCHEME, ignoreCase = true)) {
                throw Tone3000Exception.InvalidCallback("Unexpected callback URL scheme")
            }
            val rawQuery = url.rawQuery.orEmpty()
            val query = LinkedHashMap<String, String>()
            if (rawQuery.isNotEmpty()) {
                for (pair in rawQuery.split('&')) {
                    if (pair.isEmpty()) continue
                    val eqIdx = pair.indexOf('=')
                    val rawKey = if (eqIdx >= 0) pair.substring(0, eqIdx) else pair
                    val rawVal = if (eqIdx >= 0) pair.substring(eqIdx + 1) else ""
                    val k = runCatching { URLDecoder.decode(rawKey, "UTF-8") }.getOrDefault(rawKey)
                    val v = runCatching { URLDecoder.decode(rawVal, "UTF-8") }.getOrDefault(rawVal)
                    if ((k == "code" || k == "state") && k in query) {
                        throw Tone3000Exception.InvalidCallback("Duplicate $k parameter")
                    }
                    query[k] = v
                }
            }
            val err = query["error"].nonBlankOrNull()
            if (err != null) {
                throw Tone3000Exception.InvalidCallback(query["error_description"].nonBlankOrNull() ?: err)
            }
            val gotState = query["state"].nonBlankOrNull()
            if (gotState == null || gotState != expectedState) {
                throw Tone3000Exception.StateMismatch()
            }
            val code = query["code"].nonBlankOrNull()
                ?: throw Tone3000Exception.InvalidCallback("Missing authorization code")
            val toneId = query["tone_id"]?.takeIf { isValidToneId(it) }
            return Tone3000CallbackResult(code = code, state = gotState, selectedToneId = toneId)
        }

        /** Encodes key-value pairs as `application/x-www-form-urlencoded` per RFC 3986 unreserved set. */
        fun formUrlEncoded(pairs: List<Pair<String, String>>): ByteArray =
            formUrlEncodedString(pairs).toByteArray(Charsets.UTF_8)

        fun formUrlEncodedString(pairs: List<Pair<String, String>>): String =
            pairs.joinToString("&") { (k, v) -> "${percentEncodeRfc3986(k)}=${percentEncodeRfc3986(v)}" }

        fun percentEncodeRfc3986(input: String): String {
            val bytes = input.toByteArray(Charsets.UTF_8)
            val sb = StringBuilder(bytes.size * 2)
            for (b in bytes) {
                val c = b.toInt() and 0xff
                val isUnreserved = (c in 'A'.code..'Z'.code) ||
                    (c in 'a'.code..'z'.code) ||
                    (c in '0'.code..'9'.code) ||
                    c == '-'.code || c == '.'.code || c == '_'.code || c == '~'.code
                if (isUnreserved) {
                    sb.append(c.toChar())
                } else {
                    sb.append('%')
                    sb.append(UPPER_HEX[c ushr 4])
                    sb.append(UPPER_HEX[c and 0x0f])
                }
            }
            return sb.toString()
        }

        private val UPPER_HEX = "0123456789ABCDEF".toCharArray()

        /**
         * Builds the official TONE3000 v1 catalog request URL. Uses `/api/v1/tones/search` with
         * `gears=` / `format=ir` for search & IR filtering, and `/api/v1/tones/{feed}` otherwise.
         */
        fun buildTonesRequestUrl(
            feed: Tone3000Feed,
            query: String = "",
            gear: Tone3000GearFilter = Tone3000GearFilter.ALL,
            page: Int = 1,
        ): URI {
            val trimmedQuery = query.trim()
            val useSearchEndpoint = trimmedQuery.isNotEmpty() ||
                (gear == Tone3000GearFilter.IR && (feed == Tone3000Feed.TRENDING || feed == Tone3000Feed.LATEST))
            val path = if (useSearchEndpoint) {
                "/api/v1/tones/search"
            } else {
                "/api/v1/tones/${feed.wireName}"
            }
            val items = mutableListOf(
                "page" to page.coerceAtLeast(1).toString(),
                "page_size" to "24",
            )
            if (useSearchEndpoint) {
                if (trimmedQuery.isNotEmpty()) {
                    items.add("query" to trimmedQuery)
                    items.add("sort" to "best-match")
                } else {
                    items.add("sort" to if (feed == Tone3000Feed.LATEST) "newest" else "trending")
                }
                if (gear == Tone3000GearFilter.IR) {
                    items.add("format" to "ir")
                } else if (gear != Tone3000GearFilter.ALL) {
                    items.add("gears" to gear.wireName)
                }
            } else {
                if (gear == Tone3000GearFilter.IR) {
                    items.add("format" to "ir")
                } else if (gear != Tone3000GearFilter.ALL) {
                    items.add("gear" to gear.wireName)
                }
            }
            return URI("$BASE_URL$path?${formUrlEncodedString(items)}")
        }

        fun isAllowedHttpsUri(uri: URI): Boolean {
            if (!uri.scheme.equals("https", ignoreCase = true)) return false
            val host = uri.host?.lowercase(Locale.ROOT) ?: return false
            return host.isNotEmpty()
        }

        fun isTrustedTone3000Host(uri: URI): Boolean {
            if (!isAllowedHttpsUri(uri)) return false
            val host = uri.host?.lowercase(Locale.ROOT) ?: return false
            return host == "tone3000.com" || host.endsWith(".tone3000.com")
        }

        fun isValidToneId(raw: String): Boolean {
            if (raw.isEmpty() || raw.length > 64) return false
            return raw.all { ch ->
                (ch in '0'..'9') || (ch in 'A'..'Z') || (ch in 'a'..'z') || ch == '-' || ch == '_'
            }
        }

        fun decodeToneList(data: ByteArray): List<Tone3000ToneSummary> {
            val el = runCatching { json.parseToJsonElement(data.toString(Charsets.UTF_8)) }.getOrNull()
                ?: throw Tone3000Exception.DecodingError("Invalid JSON")
            val array: JsonArray = when (el) {
                is JsonArray -> el
                is JsonObject -> (el["data"] as? JsonArray)
                    ?: (el["tones"] as? JsonArray)
                    ?: (el["results"] as? JsonArray)
                    ?: JsonArray(emptyList())
                else -> throw Tone3000Exception.DecodingError("Invalid tone list container")
            }
            return array.mapNotNull { (it as? JsonObject)?.let(::parseToneObject) }
        }

        fun decodeModelList(data: ByteArray): List<Tone3000ModelVariant> {
            val el = runCatching { json.parseToJsonElement(data.toString(Charsets.UTF_8)) }.getOrNull()
                ?: throw Tone3000Exception.DecodingError("Invalid JSON")
            val array: JsonArray = when (el) {
                is JsonArray -> el
                is JsonObject -> (el["data"] as? JsonArray)
                    ?: (el["models"] as? JsonArray)
                    ?: (el["results"] as? JsonArray)
                    ?: JsonArray(emptyList())
                else -> throw Tone3000Exception.DecodingError("Invalid model list container")
            }
            return array.mapNotNull { item ->
                val obj = item as? JsonObject ?: return@mapNotNull null
                val urlStr = stringValue(obj["model_url"]) ?: stringValue(obj["url"]) ?: return@mapNotNull null
                val uri = runCatching { URI(urlStr) }.getOrNull() ?: return@mapNotNull null
                if (!isAllowedHttpsUri(uri)) return@mapNotNull null
                val lastSeg = uri.path.orEmpty().substringAfterLast('/')
                val id = stringValue(obj["id"]) ?: lastSeg
                val name = stringValue(obj["name"]).nonBlankOrNull()
                    ?: lastSeg.substringBeforeLast('.', lastSeg)
                val sizeRaw = stringValue(obj["size"]).nonBlankOrNull() ?: "Standard"
                val size = sizeRaw.replaceFirstChar { it.uppercaseChar() }
                val archRaw = stringValue(obj["architecture_version"])
                    ?: stringValue(obj["architecture"])
                    ?: ""
                val extRaw = lastSeg.substringAfterLast('.', "").lowercase(Locale.ROOT)
                val ext = extRaw.ifEmpty { "nam" }
                val arch = when {
                    ext == "wav" -> "IR WAV"
                    archRaw == "2" || archRaw.lowercase(Locale.ROOT).contains("a2") -> "NAM A2"
                    archRaw == "1" -> "NAM A1"
                    archRaw.isEmpty() -> "NAM"
                    else -> archRaw
                }
                Tone3000ModelVariant(
                    id = id,
                    name = name,
                    sizeLabel = size,
                    architecture = arch,
                    modelUrl = urlStr,
                    fileExtension = ext,
                )
            }
        }

        private fun parseJsonObject(data: ByteArray): JsonObject? = runCatching {
            json.parseToJsonElement(data.toString(Charsets.UTF_8)) as? JsonObject
        }.getOrNull()

        private fun parseToneObject(obj: JsonObject): Tone3000ToneSummary? {
            val id = stringValue(obj["id"]) ?: return null
            val title = stringValue(obj["title"]).nonBlankOrNull()
                ?: stringValue(obj["name"]).nonBlankOrNull()
                ?: "Tone #$id"
            val userObj = obj["user"] as? JsonObject
            val creator = stringValue(userObj?.get("username")).nonBlankOrNull()
                ?: stringValue(obj["username"]).nonBlankOrNull()
                ?: stringValue(obj["creator"]).nonBlankOrNull()
                ?: "TONE3000"
            val gear = stringValue(obj["gear"]).nonBlankOrNull()
                ?: stringValue(obj["platform"]).nonBlankOrNull()
                ?: "amp"
            val formatStr = stringValue(obj["format"])?.lowercase(Locale.ROOT).orEmpty()
            val desc = stringValue(obj["description"]).orEmpty()
            val dl = intValue(obj["downloads_count"]) ?: intValue(obj["downloads"]) ?: 0
            val fav = intValue(obj["favorites_count"]) ?: intValue(obj["favorites"]) ?: 0
            val lowerGear = gear.lowercase(Locale.ROOT)
            val isIR = formatStr == "ir" || lowerGear.contains("ir") || lowerGear == "cab" || lowerGear == "space"
            val isPedal = lowerGear.contains("pedal") || lowerGear.contains("outboard")
            val isFullRig = lowerGear.contains("full") || lowerGear == "amp-cab" || lowerGear == "amp_cab"
            val modelsCount = intValue(obj["models_count"])
                ?: (obj["models"] as? JsonArray)?.size
                ?: 1
            val rawImages = (obj["images"] as? JsonArray)
                ?.mapNotNull { (it as? JsonPrimitive)?.contentOrNull }
                .orEmpty()
            val validImages = rawImages.filter { str ->
                runCatching { isAllowedHttpsUri(URI(str)) }.getOrDefault(false)
            }
            val avatarUrl = stringValue(userObj?.get("avatar_url"))?.takeIf { str ->
                runCatching { isAllowedHttpsUri(URI(str)) }.getOrDefault(false)
            }
            return Tone3000ToneSummary(
                id = id,
                title = title,
                creator = creator,
                gear = gear,
                description = desc,
                downloadsCount = dl,
                favoritesCount = fav,
                isIR = isIR,
                isFullRig = isFullRig,
                isPedal = isPedal,
                modelsCount = modelsCount,
                images = validImages,
                creatorAvatarUrl = avatarUrl,
            )
        }

        private fun stringValue(el: JsonElement?): String? {
            val prim = el as? JsonPrimitive ?: return null
            val content = prim.contentOrNull ?: return null
            return content.takeIf { it.isNotEmpty() }
        }

        private fun intValue(el: JsonElement?): Int? = (el as? JsonPrimitive)?.intOrNull
    }
}
