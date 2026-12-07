package io.github.mjyoke1111.dsh_feather.runtime

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import java.io.IOException
import java.security.InvalidKeyException
import java.security.KeyStore
import java.util.Base64
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Hardware-backed AES-256-GCM secret wrapper backed by `AndroidKeyStore`.
 *
 * Ciphertext format: `"enc:v1:<base64(iv12 || ciphertext || gcmTag16)>"`.
 * Always encrypts non-empty plaintexts (including literal values beginning with
 * [PREFIX]), fails loudly with [KeystoreException] on AndroidKeyStore errors rather
 * than silently downgrading to plaintext, and passes legacy unprefixed plaintext
 * through [decrypt] unchanged.
 */
object FeatherSecureStore {
    const val KEY_ALIAS = "dsh_feather_secrets_v1"
    const val PREFIX = "enc:v1:"

    class KeystoreException(message: String, cause: Throwable? = null) : IOException(message, cause)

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
        private val keyLock = Any()
        @Volatile private var cachedKey: SecretKey? = null

        private fun getOrLoadKey(): SecretKey {
            cachedKey?.let { return it }
            return synchronized(keyLock) {
                cachedKey?.let { return@synchronized it }
                keyProvider().also { cachedKey = it }
            }
        }

        private fun evictKey(staleKey: SecretKey) {
            synchronized(keyLock) {
                if (cachedKey === staleKey) {
                    cachedKey = null
                }
            }
        }

        private fun <T> withKeyRetry(accessErrorPrefix: String, op: (SecretKey) -> T): T {
            var attempt = 0
            while (true) {
                val key = try {
                    getOrLoadKey()
                } catch (e: KeystoreException) {
                    throw e
                } catch (t: Throwable) {
                    throw KeystoreException(
                        "$accessErrorPrefix: ${t.message ?: t.javaClass.simpleName}",
                        t,
                    )
                }
                try {
                    return op(key)
                } catch (t: KeyPermanentlyInvalidatedException) {
                    evictKey(key)
                    if (attempt++ == 0) continue
                    throw t
                } catch (t: InvalidKeyException) {
                    evictKey(key)
                    if (attempt++ == 0) continue
                    throw t
                }
            }
        }

        fun encrypt(plaintext: String): String {
            if (plaintext.isEmpty()) return plaintext
            return try {
                withKeyRetry("Keystore encryption failed") { key ->
                    val cipher = Cipher.getInstance(TRANSFORMATION)
                    cipher.init(Cipher.ENCRYPT_MODE, key)
                    val iv = cipher.iv
                    if (iv == null || iv.size != GCM_IV_BYTES) {
                        throw KeystoreException("Invalid AES-GCM IV length: ${iv?.size ?: 0}")
                    }
                    val ciphertext = cipher.doFinal(plaintext.toByteArray(Charsets.UTF_8))
                    val combined = ByteArray(iv.size + ciphertext.size)
                    System.arraycopy(iv, 0, combined, 0, iv.size)
                    System.arraycopy(ciphertext, 0, combined, iv.size, ciphertext.size)
                    PREFIX + Base64.getEncoder().encodeToString(combined)
                }
            } catch (e: KeystoreException) {
                throw e
            } catch (t: Throwable) {
                throw KeystoreException(
                    "Keystore encryption failed: ${t.message ?: t.javaClass.simpleName}",
                    t,
                )
            }
        }

        fun decrypt(value: String): String? {
            if (!value.startsWith(PREFIX)) return value
            val combined = try {
                Base64.getDecoder().decode(value.removePrefix(PREFIX))
            } catch (_: IllegalArgumentException) {
                return null
            }
            if (combined.size <= GCM_IV_BYTES + GCM_TAG_BYTES) {
                return null
            }
            return try {
                withKeyRetry("Keystore key access failed") { key ->
                    val cipher = Cipher.getInstance(TRANSFORMATION)
                    val spec = GCMParameterSpec(GCM_TAG_BITS, combined, 0, GCM_IV_BYTES)
                    cipher.init(Cipher.DECRYPT_MODE, key, spec)
                    val plaintext = cipher.doFinal(combined, GCM_IV_BYTES, combined.size - GCM_IV_BYTES)
                    String(plaintext, Charsets.UTF_8)
                }
            } catch (_: AEADBadTagException) {
                null
            } catch (e: KeystoreException) {
                throw e
            } catch (t: Throwable) {
                throw KeystoreException(
                    "Keystore decryption failed: ${t.message ?: t.javaClass.simpleName}",
                    t,
                )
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
