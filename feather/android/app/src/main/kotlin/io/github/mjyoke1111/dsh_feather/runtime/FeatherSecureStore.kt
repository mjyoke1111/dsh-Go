package io.github.mjyoke1111.dsh_feather.runtime

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.security.KeyStore
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Hardware-backed AES-256-GCM secret wrapper backed by `AndroidKeyStore`.
 *
 * Ciphertext format: `"enc:v1:<base64(iv12 || ciphertext || gcmTag16)>"`.
 * Falls back safely if AndroidKeyStore is unavailable or throws on OEM devices,
 * and passes legacy unprefixed plaintext through [decrypt] unchanged.
 */
object FeatherSecureStore {
    const val KEY_ALIAS = "dsh_feather_secrets_v1"
    const val PREFIX = "enc:v1:"

    private const val ANDROID_KEYSTORE = "AndroidKeyStore"
    private const val TRANSFORMATION = "AES/GCM/NoPadding"
    private const val KEY_SIZE_BITS = 256
    private const val GCM_IV_BYTES = 12
    private const val GCM_TAG_BITS = 128
    private const val GCM_TAG_BYTES = GCM_TAG_BITS / 8

    private val keystoreLock = Any()

    private val defaultEngine = Engine(::getOrCreateKeystoreKey)

    fun encrypt(plaintext: String): String = defaultEngine.encrypt(plaintext)

    fun decrypt(value: String): String? = defaultEngine.decrypt(value)

    internal class Engine(private val keyProvider: () -> SecretKey) {
        fun encrypt(plaintext: String): String {
            if (plaintext.isEmpty() || plaintext.startsWith(PREFIX)) return plaintext
            return try {
                val key = keyProvider()
                val cipher = Cipher.getInstance(TRANSFORMATION)
                cipher.init(Cipher.ENCRYPT_MODE, key)
                val iv = cipher.iv
                if (iv == null || iv.size != GCM_IV_BYTES) {
                    return plaintext
                }
                val ciphertext = cipher.doFinal(plaintext.toByteArray(Charsets.UTF_8))
                val combined = ByteArray(iv.size + ciphertext.size)
                System.arraycopy(iv, 0, combined, 0, iv.size)
                System.arraycopy(ciphertext, 0, combined, iv.size, ciphertext.size)
                PREFIX + Base64.getEncoder().encodeToString(combined)
            } catch (_: Throwable) {
                // Safe fallback so broken OEM keystores never block saving credentials.
                plaintext
            }
        }

        fun decrypt(value: String): String? {
            if (!value.startsWith(PREFIX)) return value
            return try {
                val encoded = value.removePrefix(PREFIX)
                val combined = Base64.getDecoder().decode(encoded)
                if (combined.size <= GCM_IV_BYTES + GCM_TAG_BYTES) {
                    return null
                }
                val key = keyProvider()
                val cipher = Cipher.getInstance(TRANSFORMATION)
                val spec = GCMParameterSpec(GCM_TAG_BITS, combined, 0, GCM_IV_BYTES)
                cipher.init(Cipher.DECRYPT_MODE, key, spec)
                val plaintext = cipher.doFinal(combined, GCM_IV_BYTES, combined.size - GCM_IV_BYTES)
                String(plaintext, Charsets.UTF_8)
            } catch (_: Throwable) {
                null
            }
        }
    }

    private fun getOrCreateKeystoreKey(): SecretKey = synchronized(keystoreLock) {
        val keyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        val existing = (keyStore.getEntry(KEY_ALIAS, null) as? KeyStore.SecretKeyEntry)?.secretKey
        if (existing != null) return existing

        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE)
        val spec = KeyGenParameterSpec.Builder(
            KEY_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(KEY_SIZE_BITS)
            .setRandomizedEncryptionRequired(true)
            .build()
        generator.init(spec)
        generator.generateKey()
    }
}
