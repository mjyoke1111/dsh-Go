package io.github.mjyoke1111.dsh_feather.runtime

import java.io.File
import java.io.IOException
import java.io.InterruptedIOException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicLong

/**
 * Native extraction telemetry and fused streaming SHA-256 digest returned by
 * [NativeExtractor.extractZstdTarVerified].
 */
data class NativeExtractStats(
    val bytesRead: Long,
    val uncompressedBytes: Long,
    val entriesExtracted: Long,
    val elapsedMs: Long,
    val sha256Hex: String,
)

/**
 * JNI bridge to the native ARM64 C streaming Zstandard + multi-threaded POSIX tar
 * extractor (`libfeather_extract.so`) with fused single-pass FIPS 180-4 SHA-256
 * verification.
 *
 * Safe to reference in JVM unit tests where the native Android `.so` is absent:
 * [isAvailable] evaluates to `false` without throwing during class initialization.
 */
object NativeExtractor {
    private const val MIN_WORKERS = 1
    private const val MAX_WORKERS = 16
    private const val DEFAULT_MAX_WORKERS = 6
    private const val DEFAULT_MIN_WORKERS = 2
    private const val STATS_OUT_LENGTH = 4

    private class ActiveCallbacks(
        val isCancelled: () -> Boolean,
        val onProgress: ((readBytes: Long, totalBytes: Long, entriesExtracted: Long) -> Unit)?,
    )

    private val nextToken = AtomicLong(1L)
    private val activeCallbacks = ConcurrentHashMap<Long, ActiveCallbacks>()

    @Volatile
    var loadError: String? = null
        private set

    val isAvailable: Boolean = try {
        System.loadLibrary("feather_extract")
        loadError = null
        true
    } catch (t: Throwable) {
        loadError = t.message?.takeIf { it.isNotBlank() } ?: t.javaClass.simpleName
        false
    }

    internal fun activeCallbackCount(): Int = activeCallbacks.size

    fun defaultWorkerCount(): Int =
        Runtime.getRuntime().availableProcessors().coerceIn(DEFAULT_MIN_WORKERS, DEFAULT_MAX_WORKERS)

    /**
     * Extracts a `.tar.zst` [archiveFile] directly into [destDir] using the native
     * streaming Zstd decoder and bounded POSIX writer thread pool.
     *
     * Backwards-compatible wrapper over [extractZstdTarVerified].
     *
     * @throws InterruptedIOException if [isCancelled] returns `true` before or during extraction.
     * @throws IOException if the native library is unavailable or extraction fails.
     */
    @Throws(IOException::class)
    fun extractZstdTar(
        archiveFile: File,
        destDir: File,
        workers: Int = defaultWorkerCount(),
        isCancelled: () -> Boolean = { false },
        onProgress: (readBytes: Long, totalBytes: Long, entries: Int) -> Unit = { _, _, _ -> },
    ) {
        extractZstdTarVerified(
            archiveFile = archiveFile,
            destDir = destDir,
            expectedSha256Hex = null,
            workerThreads = workers.coerceIn(MIN_WORKERS, MAX_WORKERS),
            isCancelled = isCancelled,
            onProgress = { readBytes, totalBytes, entriesExtracted ->
                onProgress(
                    readBytes,
                    totalBytes,
                    entriesExtracted.coerceAtMost(Int.MAX_VALUE.toLong()).toInt(),
                )
            },
        )
    }

    /**
     * Extracts a `.tar.zst` [archiveFile] directly into [destDir] while computing
     * a fused single-pass FIPS 180-4 SHA-256 digest over all raw bytes read from
     * [archiveFile] and measuring monotonic extraction duration.
     *
     * When [expectedSha256Hex] is non-null, it is validated case-insensitively as a
     * 64-character hex digest and compared in constant time before returning; any
     * mismatch throws an [IOException] describing `"SHA-256 mismatch"`.
     *
     * @throws InterruptedIOException if [isCancelled] returns `true` before or during extraction.
     * @throws IOException if the native library is unavailable, [expectedSha256Hex] is invalid
     *   or mismatches, or extraction fails.
     */
    @Throws(IOException::class)
    fun extractZstdTarVerified(
        archiveFile: File,
        destDir: File,
        expectedSha256Hex: String? = null,
        workerThreads: Int = 0,
        isCancelled: () -> Boolean = { false },
        onProgress: ((readBytes: Long, totalBytes: Long, entriesExtracted: Long) -> Unit)? = null,
    ): NativeExtractStats {
        if (!isAvailable) {
            val detail = loadError?.let { ": $it" }.orEmpty()
            throw IOException("Native extractor library (libfeather_extract.so) is not available$detail")
        }
        if (isCancelled()) {
            throw InterruptedIOException("Native zstd tar extraction cancelled")
        }
        if (expectedSha256Hex != null && !isValidSha256Hex(expectedSha256Hex)) {
            throw IOException("Invalid expected_sha256_hex: must be 64 hex characters")
        }
        if (!archiveFile.isFile) {
            throw IOException("Archive file does not exist: ${archiveFile.path}")
        }
        if (!destDir.exists() && !destDir.mkdirs() && !destDir.isDirectory) {
            throw IOException("Failed to create destination directory: ${destDir.path}")
        }

        val effectiveWorkers = if (workerThreads <= 0) {
            defaultWorkerCount()
        } else {
            workerThreads.coerceIn(MIN_WORKERS, MAX_WORKERS)
        }
        val statsOut = LongArray(STATS_OUT_LENGTH)
        val token = nextToken.getAndIncrement()
        activeCallbacks[token] = ActiveCallbacks(isCancelled, onProgress)
        val computedSha256 = try {
            nativeExtractZstdTar(
                archivePath = archiveFile.absolutePath,
                destDirPath = destDir.absolutePath,
                expectedSha256Hex = expectedSha256Hex,
                workers = effectiveWorkers,
                callbackToken = token,
                statsOut = statsOut,
            ) ?: throw IOException("Native extractor returned null SHA-256 digest")
        } finally {
            activeCallbacks.remove(token)
        }
        return NativeExtractStats(
            bytesRead = statsOut[0],
            uncompressedBytes = statsOut[1],
            entriesExtracted = statsOut[2],
            elapsedMs = statsOut[3],
            sha256Hex = computedSha256,
        )
    }

    private fun isValidSha256Hex(hex: String): Boolean {
        if (hex.length != 64) return false
        for (i in 0 until 64) {
            val c = hex[i]
            val valid = (c in '0'..'9') || (c in 'a'..'f') || (c in 'A'..'F')
            if (!valid) return false
        }
        return true
    }

    /**
     * Invoked directly from `feather_extract_jni.c` on the calling thread.
     * Returns `true` to request immediate cancellation.
     */
    private fun dispatchProgress(
        token: Long,
        readBytes: Long,
        totalBytes: Long,
        entries: Long,
    ): Boolean {
        val cb = activeCallbacks[token] ?: return false
        if (cb.isCancelled()) return true
        cb.onProgress?.invoke(readBytes, totalBytes, entries)
        return cb.isCancelled()
    }

    private external fun nativeExtractZstdTar(
        archivePath: String,
        destDirPath: String,
        expectedSha256Hex: String?,
        workers: Int,
        callbackToken: Long,
        statsOut: LongArray,
    ): String?
}
