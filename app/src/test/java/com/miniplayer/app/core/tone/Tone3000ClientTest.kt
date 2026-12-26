package com.miniplayer.app.core.tone

import java.net.URI
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class Tone3000ClientTest {

    @Test
    fun pkceS256AuthorizeUrlAndCallbackValidationMatchRfc7636() {
        val secrets = InMemoryToneSecretStore()
        val client = Tone3000Client(secrets = secrets)

        // Missing publishable key throws
        val pkce = Tone3000PKCEPair.generate()
        try {
            client.buildAuthorizeUrl(pkce)
            fail("Expected MissingPublishableKey")
        } catch (_: Tone3000Exception.MissingPublishableKey) {
            // Expected
        }

        // RFC 7636 Appendix B S256 test vector
        assertEquals(
            "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM",
            Tone3000PKCEPair.sha256Base64Url("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
        )

        client.publishableKey = "t3k_pub_test_key"
        val authUri = client.buildAuthorizeUrl(pkce = pkce, selectToneFlow = true, format = "nam")
        assertEquals("https", authUri.scheme)
        assertEquals("www.tone3000.com", authUri.host)
        assertEquals("/api/v1/oauth/authorize", authUri.path)
        val q = parseQuery(authUri)
        assertEquals("t3k_pub_test_key", q["client_id"])
        assertEquals("miniplayer://oauth/tone3000", q["redirect_uri"])
        assertEquals("code", q["response_type"])
        assertEquals("S256", q["code_challenge_method"])
        assertEquals(pkce.challenge, q["code_challenge"])
        assertEquals(pkce.state, q["state"])
        assertEquals("select_tone", q["prompt"])
        assertEquals("nam", q["format"])

        // Process-death PKCE & pendingWebSelectedToneId persistence
        client.savePendingPkce(pkce)
        assertEquals(pkce, client.loadPendingPkce())
        client.pendingWebSelectedToneId = "98765"
        assertEquals("98765", client.pendingWebSelectedToneId)
        client.clearPendingPkce()
        assertNull(client.loadPendingPkce())

        // Valid callback with tone_id
        val cbUri = URI("miniplayer://oauth/tone3000?code=abc123&state=${pkce.state}&tone_id=98765")
        val parsed = Tone3000Client.parseCallbackUrl(cbUri, expectedState = pkce.state)
        assertEquals("abc123", parsed.code)
        assertEquals("98765", parsed.selectedToneId)

        // State mismatch, missing state, empty state, duplicate code, wrong scheme all rejected
        for (bad in listOf(
            URI("miniplayer://oauth/tone3000?code=abc123&state=wrong"),
            URI("miniplayer://oauth/tone3000?code=abc123"),
            URI("miniplayer://oauth/tone3000?code=abc123&state="),
        )) {
            try {
                Tone3000Client.parseCallbackUrl(bad, expectedState = pkce.state)
                fail("Expected StateMismatch for $bad")
            } catch (_: Tone3000Exception.StateMismatch) {
                // Expected
            }
        }
        try {
            Tone3000Client.parseCallbackUrl(
                URI("miniplayer://oauth/tone3000?code=a&code=b&state=${pkce.state}"),
                expectedState = pkce.state,
            )
            fail("Expected InvalidCallback on duplicate code")
        } catch (_: Tone3000Exception.InvalidCallback) {
            // Expected
        }
        try {
            Tone3000Client.parseCallbackUrl(
                URI("https://oauth/tone3000?code=a&state=${pkce.state}"),
                expectedState = pkce.state,
            )
            fail("Expected InvalidCallback on wrong scheme")
        } catch (_: Tone3000Exception.InvalidCallback) {
            // Expected
        }
    }

    @Test
    fun v1SearchFeedUrlBuilderFormEncodingAndSecurityChecksWork() {
        // RFC 3986 form encoding (ASCII + UTF-8 non-ASCII)
        val form = Tone3000Client.formUrlEncoded(
            listOf(
                "grant_type" to "authorization_code",
                "redirect_uri" to "miniplayer://oauth/tone3000",
            ),
        ).toString(Charsets.UTF_8)
        assertEquals("grant_type=authorization_code&redirect_uri=miniplayer%3A%2F%2Foauth%2Ftone3000", form)

        val nonAscii = Tone3000Client.formUrlEncoded(listOf("q" to "迷星叫")).toString(Charsets.UTF_8)
        assertTrue(nonAscii.startsWith("q=%E8%BF%B7"))

        // Search endpoint routing
        val searchFullRig = Tone3000Client.buildTonesRequestUrl(
            feed = Tone3000Feed.TRENDING,
            query = "JCM800",
            gear = Tone3000GearFilter.FULL_RIG,
        )
        assertEquals("/api/v1/tones/search", searchFullRig.path)
        val qRig = parseQuery(searchFullRig)
        assertEquals("amp-cab", qRig["gears"])
        assertEquals("JCM800", qRig["query"])

        val irBrowse = Tone3000Client.buildTonesRequestUrl(
            feed = Tone3000Feed.TRENDING,
            query = "",
            gear = Tone3000GearFilter.IR,
        )
        assertEquals("/api/v1/tones/search", irBrowse.path)
        assertEquals("ir", parseQuery(irBrowse)["format"])

        val favFeed = Tone3000Client.buildTonesRequestUrl(
            feed = Tone3000Feed.FAVORITED,
            query = "",
            gear = Tone3000GearFilter.PEDAL,
        )
        assertEquals("/api/v1/tones/favorited", favFeed.path)
        assertEquals("pedal", parseQuery(favFeed)["gear"])

        // HTTPS-only, trusted hosts, and traversal tone IDs
        assertTrue(Tone3000Client.isTrustedTone3000Host(URI("https://tone3000.com/a.nam")))
        assertTrue(Tone3000Client.isTrustedTone3000Host(URI("https://cdn.tone3000.com/a.nam")))
        assertFalse(Tone3000Client.isTrustedTone3000Host(URI("https://tone3000.com.evil.com/a.nam")))
        assertFalse(Tone3000Client.isTrustedTone3000Host(URI("http://www.tone3000.com/a.nam")))

        assertTrue(Tone3000Client.isValidToneId("tone_123-abc"))
        assertFalse(Tone3000Client.isValidToneId("../me"))
        assertFalse(Tone3000Client.isValidToneId("12/34"))
    }

    @Test
    fun jsonDecodersHandleTonesModelsArchitectureAndFilterInsecureUrls() {
        val tonesJson = """
            {
              "data": [
                {
                  "id": 800,
                  "title": "1983 Marshall JCM800 2203",
                  "gear": "amp-cab",
                  "downloads_count": 1200,
                  "favorites_count": 300,
                  "images": [
                    "http://insecure.example.com/skip.jpg",
                    "https://assets.tone3000.com/tones/800/front.jpg"
                  ],
                  "user": {
                    "username": "t3k_pro",
                    "avatar_url": "https://assets.tone3000.com/u/1.png"
                  }
                }
              ]
            }
        """.trimIndent().toByteArray()

        val tones = Tone3000Client.decodeToneList(tonesJson)
        assertEquals(1, tones.size)
        assertEquals("800", tones[0].id)
        assertEquals("t3k_pro", tones[0].creator)
        assertTrue(tones[0].isFullRig)
        assertEquals(ToneAssetKind.FULL_RIG, tones[0].inferredKind)
        assertEquals(listOf("https://assets.tone3000.com/tones/800/front.jpg"), tones[0].images)
        assertEquals("https://assets.tone3000.com/tones/800/front.jpg", tones[0].primaryImageUrl)
        assertEquals("https://assets.tone3000.com/u/1.png", tones[0].creatorAvatarUrl)

        val modelsJson = """
            {
              "data": [
                { "id": 1, "name": "evil", "model_url": "file:///etc/passwd" },
                { "id": 2, "name": "http", "model_url": "http://cdn.tone3000.com/m.nam" },
                {
                  "id": 77,
                  "name": "JCM800 A2",
                  "size": "standard",
                  "architecture_version": 2,
                  "model_url": "https://assets.tone3000.com/models/77.nam"
                }
              ]
            }
        """.trimIndent().toByteArray()

        val models = Tone3000Client.decodeModelList(modelsJson)
        assertEquals(1, models.size)
        assertEquals("77", models[0].id)
        assertEquals("Standard", models[0].sizeLabel)
        assertEquals("NAM A2", models[0].architecture)
        assertEquals("nam", models[0].fileExtension)
    }

    @Test
    fun signOutDuringInFlightRefreshDoesNotReviveTokens() = runBlocking {
        val secrets = InMemoryToneSecretStore().apply {
            write("publishable_key", "t3k_pub_test")
            write("access_token", "expired_access")
            write("refresh_token", "old_refresh")
            write("expires_at", "1.0")
        }
        val refreshEntered = CountDownLatch(1)
        val releaseRefresh = CountDownLatch(1)
        val executor = Executors.newFixedThreadPool(2)
        val dispatcher = executor.asCoroutineDispatcher()
        try {
            val client = Tone3000Client(
                secrets = secrets,
                ioDispatcher = dispatcher,
                httpExecutor = { _, _, _, body, _ ->
                    val form = body?.toString(Charsets.UTF_8).orEmpty()
                    assertTrue(form.contains("grant_type=refresh_token"))
                    refreshEntered.countDown()
                    assertTrue(releaseRefresh.await(5, TimeUnit.SECONDS))
                    200 to """{"access_token":"revived_access","refresh_token":"revived_refresh","expires_in":3600}"""
                        .toByteArray()
                },
            )
            val refreshDeferred = async(Dispatchers.Default) { client.refreshTokenIfNeeded() }
            assertTrue(refreshEntered.await(5, TimeUnit.SECONDS))

            client.signOut()
            assertFalse(client.isSignedIn)
            assertNull(secrets.read("access_token"))
            releaseRefresh.countDown()

            try {
                refreshDeferred.await()
                fail("Expected stale refresh to abort after signOut()")
            } catch (_: CancellationException) {
                // Expected
            }

            assertFalse(client.isSignedIn)
            assertNull(secrets.read("access_token"))
            assertNull(secrets.read("refresh_token"))
            assertNull(secrets.read("expires_at"))
        } finally {
            dispatcher.close()
            executor.shutdownNow()
        }
    }

    @Test
    fun reSignInDuringStaleRefreshPreservesNewTokensAndPendingPkceAcross401And200() = runBlocking {
        for (staleStatus in listOf(401, 400, 200)) {
            val secrets = InMemoryToneSecretStore().apply {
                write("publishable_key", "t3k_pub_test")
                write("access_token", "old_access_$staleStatus")
                write("refresh_token", "old_refresh_$staleStatus")
                write("expires_at", "1.0")
            }
            val refreshEntered = CountDownLatch(1)
            val releaseRefresh = CountDownLatch(1)
            val executor = Executors.newFixedThreadPool(2)
            val dispatcher = executor.asCoroutineDispatcher()
            try {
                val client = Tone3000Client(
                    secrets = secrets,
                    ioDispatcher = dispatcher,
                    httpExecutor = { _, _, _, body, _ ->
                        val form = body?.toString(Charsets.UTF_8).orEmpty()
                        when {
                            form.contains("grant_type=refresh_token") -> {
                                refreshEntered.countDown()
                                assertTrue(releaseRefresh.await(5, TimeUnit.SECONDS))
                                if (staleStatus == 200) {
                                    200 to """{"access_token":"stale_access","refresh_token":"stale_refresh","expires_in":3600}"""
                                        .toByteArray()
                                } else {
                                    staleStatus to """{"error":"invalid_grant"}""".toByteArray()
                                }
                            }
                            form.contains("grant_type=authorization_code") -> {
                                200 to """{"access_token":"new_access_$staleStatus","refresh_token":"new_refresh_$staleStatus","expires_in":3600}"""
                                    .toByteArray()
                            }
                            else -> fail("Unexpected token body: $form") as Nothing
                        }
                    },
                )

                val staleRefresh = async(Dispatchers.Default) { client.refreshTokenIfNeeded() }
                assertTrue(refreshEntered.await(5, TimeUnit.SECONDS))

                val pkce = Tone3000PKCEPair.generate()
                client.savePendingPkce(pkce)
                client.exchangeCodeForToken(code = "fresh_code_$staleStatus", pkce = pkce)
                assertEquals("new_access_$staleStatus", secrets.read("access_token"))

                // Release stale refresh (401/400/200) -> must NOT wipe new tokens or pending PKCE.
                releaseRefresh.countDown()
                try {
                    staleRefresh.await()
                    fail("Stale refresh ($staleStatus) must not succeed after re-sign-in")
                } catch (_: CancellationException) {
                    // Expected
                }

                assertTrue(client.isSignedIn)
                assertEquals("new_access_$staleStatus", secrets.read("access_token"))
                assertEquals("new_refresh_$staleStatus", secrets.read("refresh_token"))
                assertEquals(pkce, client.loadPendingPkce())
            } finally {
                dispatcher.close()
                executor.shutdownNow()
            }
        }
    }

    @Test
    fun refreshAutoSignOutOn401PreservesPendingBrowserPkceForReSignIn() = runBlocking {
        val secrets = InMemoryToneSecretStore().apply {
            write("publishable_key", "t3k_pub_test")
            write("access_token", "expired_access")
            write("refresh_token", "revoked_refresh")
            write("expires_at", "1.0")
        }
        val pkce = Tone3000PKCEPair.generate()
        val client = Tone3000Client(
            secrets = secrets,
            httpExecutor = { _, _, _, _, _ ->
                401 to """{"error":"invalid_grant"}""".toByteArray()
            },
        )
        client.savePendingPkce(pkce)

        try {
            client.refreshTokenIfNeeded()
            fail("Expected NotAuthenticated on 401 refresh")
        } catch (_: Tone3000Exception.NotAuthenticated) {
            // Expected
        }

        assertFalse(client.isSignedIn)
        assertNull(secrets.read("access_token"))
        assertNull(secrets.read("refresh_token"))
        assertEquals("401 refresh auto-sign-out must preserve active browser PKCE", pkce, client.loadPendingPkce())
    }

    @Test
    fun signOutMidExchangeAbortsWithoutWritingTokensAndFailedExchangeKeepsSession() = runBlocking {
        val secrets = InMemoryToneSecretStore().apply {
            write("publishable_key", "t3k_pub_test")
        }
        val exchangeEntered = CountDownLatch(1)
        val releaseExchange = CountDownLatch(1)
        val executor = Executors.newFixedThreadPool(2)
        val dispatcher = executor.asCoroutineDispatcher()
        try {
            val client = Tone3000Client(
                secrets = secrets,
                ioDispatcher = dispatcher,
                httpExecutor = { _, _, _, body, _ ->
                    val form = body?.toString(Charsets.UTF_8).orEmpty()
                    assertTrue(form.contains("grant_type=authorization_code"))
                    exchangeEntered.countDown()
                    assertTrue(releaseExchange.await(5, TimeUnit.SECONDS))
                    200 to """{"access_token":"ghost_access","refresh_token":"ghost_refresh","expires_in":3600}"""
                        .toByteArray()
                },
            )
            val pkce = Tone3000PKCEPair.generate()
            val exchangeDeferred = async(Dispatchers.Default) {
                client.exchangeCodeForToken(code = "mid_signout", pkce = pkce)
            }
            assertTrue(exchangeEntered.await(5, TimeUnit.SECONDS))

            client.signOut()
            releaseExchange.countDown()

            try {
                exchangeDeferred.await()
                fail("Expected CancellationException when signOut() ran mid-exchange")
            } catch (_: CancellationException) {
                // Expected
            }

            assertFalse(client.isSignedIn)
            assertNull(secrets.read("access_token"))
            assertNull(secrets.read("refresh_token"))

            // Failed exchange while already signed in must not disturb active session/refresh.
            secrets.write("access_token", "active_expired")
            secrets.write("refresh_token", "active_refresh")
            secrets.write("expires_at", "1.0")
            val activeClient = Tone3000Client(
                secrets = secrets,
                ioDispatcher = dispatcher,
                httpExecutor = { _, _, _, body, _ ->
                    val form = body?.toString(Charsets.UTF_8).orEmpty()
                    if (form.contains("grant_type=authorization_code")) {
                        500 to "server error".toByteArray()
                    } else {
                        200 to """{"access_token":"refreshed_ok","refresh_token":"active_refresh_2","expires_in":3600}"""
                            .toByteArray()
                    }
                },
            )
            try {
                activeClient.exchangeCodeForToken(code = "bad_code", pkce = pkce)
                fail("Expected HttpError(500)")
            } catch (e: Tone3000Exception.HttpError) {
                assertEquals(500, e.code)
            }
            val refreshed = activeClient.refreshTokenIfNeeded()
            assertEquals("refreshed_ok", refreshed)
            assertEquals("refreshed_ok", secrets.read("access_token"))
        } finally {
            dispatcher.close()
            executor.shutdownNow()
        }
    }

    private fun parseQuery(uri: URI): Map<String, String> =
        uri.rawQuery.orEmpty()
            .split('&')
            .filter { it.isNotEmpty() }
            .associate { pair ->
                val idx = pair.indexOf('=')
                if (idx >= 0) {
                    java.net.URLDecoder.decode(pair.substring(0, idx), "UTF-8") to
                        java.net.URLDecoder.decode(pair.substring(idx + 1), "UTF-8")
                } else {
                    pair to ""
                }
            }
}
