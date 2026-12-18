package com.miniplayer.app.core.tone

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.security.KeyStore
import java.util.Base64
import java.util.concurrent.locks.ReentrantLock
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import kotlin.concurrent.withLock

/**
 * Secret storage abstraction for TONE3000 publishable key, OAuth tokens, PKCE verifier/state,
 * and pending Web Picker tone ID.
 */
interface ToneSecretStore {
    fun read(key: String): String?
    fun write(key: String, value: String): Boolean
    fun delete(key: String)
}

/** Pure-JVM thread-safe in-memory secret store for unit tests and headless runs. */
class InMemoryToneSecretStore : ToneSecretStore {
    private val lock = ReentrantLock()
    private val map = HashMap<String, String>()

    override fun read(key: String): String? = lock.withLock { map[key] }

    override fun write(key: String, value: String): Boolean = lock.withLock {
        map[key] = value
        true
    }

    override fun delete(key: String) {
        lock.withLock { map.remove(key) }
    }
}

/**
 * Android KeyStore AES-256-GCM backed secret store persisting encrypted blobs in private
 * `SharedPreferences`. Falls back cleanly to in-memory storage if AndroidKeyStore is unavailable
 * (e.g. under stubbed JVM tests).
 */
class AndroidKeystoreSecretStore(
    context: Context,
    prefsName: String = DEFAULT_PREFS_NAME,
    private val keyAlias: String = DEFAULT_KEY_ALIAS,
) : ToneSecretStore {
    private val appContext = context.applicationContext
    private val lock = ReentrantLock()
    private val fallback = InMemoryToneSecretStore()

    private val prefs = runCatching {
        appContext.getSharedPreferences(prefsName, Context.MODE_PRIVATE)
    }.getOrNull()

    override fun read(key: String): String? = lock.withLock {
        val sp = prefs ?: return@withLock fallback.read(key)
        val encoded = sp.getString(key, null) ?: return@withLock fallback.read(key)
        val secretKey = getOrCreateSecretKey() ?: return@withLock fallback.read(key)
        runCatching { decrypt(secretKey, encoded) }.getOrElse { fallback.read(key) }
    }

    override fun write(key: String, value: String): Boolean = lock.withLock {
        val sp = prefs
        val secretKey = if (sp != null) getOrCreateSecretKey() else null
        if (sp == null || secretKey == null) {
            return@withLock fallback.write(key, value)
        }
        val encrypted = runCatching { encrypt(secretKey, value) }.getOrNull()
            ?: return@withLock fallback.write(key, value)
        sp.edit().putString(key, encrypted).apply()
        fallback.write(key, value)
        true
    }

    override fun delete(key: String) {
        lock.withLock {
            prefs?.edit()?.remove(key)?.apply()
            fallback.delete(key)
        }
    }

    private fun getOrCreateSecretKey(): SecretKey? = runCatching {
        val ks = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        (ks.getKey(keyAlias, null) as? SecretKey)?.let { return@runCatching it }
        val keyGen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE)
        val spec = KeyGenParameterSpec.Builder(
            keyAlias,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .build()
        keyGen.init(spec)
        keyGen.generateKey()
    }.getOrNull()

    private fun encrypt(secretKey: SecretKey, plainText: String): String {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, secretKey)
        val iv = cipher.iv
        val cipherBytes = cipher.doFinal(plainText.toByteArray(Charsets.UTF_8))
        val combined = ByteArray(1 + iv.size + cipherBytes.size)
        combined[0] = iv.size.toByte()
        System.arraycopy(iv, 0, combined, 1, iv.size)
        System.arraycopy(cipherBytes, 0, combined, 1 + iv.size, cipherBytes.size)
        return Base64.getEncoder().encodeToString(combined)
    }

    private fun decrypt(secretKey: SecretKey, encoded: String): String {
        val combined = Base64.getDecoder().decode(encoded)
        require(combined.size > 13) { "Corrupt ciphertext" }
        val ivLen = combined[0].toInt() and 0xff
        require(ivLen in 12..16 && combined.size > 1 + ivLen) { "Invalid IV length" }
        val iv = combined.copyOfRange(1, 1 + ivLen)
        val cipherBytes = combined.copyOfRange(1 + ivLen, combined.size)
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.DECRYPT_MODE, secretKey, GCMParameterSpec(GCM_TAG_BITS, iv))
        return String(cipher.doFinal(cipherBytes), Charsets.UTF_8)
    }

    companion object {
        private const val ANDROID_KEYSTORE = "AndroidKeyStore"
        private const val DEFAULT_PREFS_NAME = "miniplayer_tone_secrets"
        private const val DEFAULT_KEY_ALIAS = "miniplayer_tone3000_aes_gcm"
        private const val TRANSFORMATION = "AES/GCM/NoPadding"
        private const val GCM_TAG_BITS = 128
    }
}
