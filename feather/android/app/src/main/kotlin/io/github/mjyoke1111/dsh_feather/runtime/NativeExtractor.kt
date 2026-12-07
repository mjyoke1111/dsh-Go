package io.github.mjyoke1111.dsh_feather.runtime

import java.io.File
import java.io.IOException
import java.io.InterruptedIOException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicLong

/**
 * JNI bridge to the native ARM64 C streaming Zstandard + multi-threaded POSIX tar
 * extractor (`libfeather_extract.so`).
 *
 * Safe to reference in JVM unit tests where the native Android `.so` is absent:
 * [isAvailable] evaluates to `false` without throwing during class initialization.
 */
object NativeExtractor {
    private const val MIN_WORKERS = 1
    private const val MAX_WORKERS = 16
    private const val DEFAULT_MAX_WORKERS = 6
    private const val DEFAULT_MIN_WORKERS = 2

    private class ActiveCallbacks(
        val isCancelled: () -> Boolean,
        val onProgress: (readBytes: Long, totalBytes: Long, entries: Int) -> Unit,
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
     * @throws InterruptedIOException if [isCancelled] returns `true` before or during extraction.
     * @throws IOException if the native library is unavailable or extraction fails.
     */
    fun extractZstdTar(
        archiveFile: File,
        destDir: File,
        workers: Int = defaultWorkerCount(),
        isCancelled: () -> Boolean = { false },
        onProgress: (readBytes: Long, totalBytes: Long, entries: Int) -> Unit = { _, _, _ -> },
    ) {
        if (!isAvailable) {
            val detail = loadError?.let { ": $it" }.orEmpty()
            throw IOException("Native extractor library (libfeather_extract.so) is not available$detail")
        }
        if (isCancelled()) {
            throw InterruptedIOException("Native zstd tar extraction cancelled")
        }
        if (!archiveFile.isFile) {
            throw IOException("Archive file does not exist: ${archiveFile.path}")
        }
        if (!destDir.exists() && !destDir.mkdirs() && !destDir.isDirectory) {
            throw IOException("Failed to create destination directory: ${destDir.path}")
        }

        val clampedWorkers = workers.coerceIn(MIN_WORKERS, MAX_WORKERS)
        val token = nextToken.getAndIncrement()
        activeCallbacks[token] = ActiveCallbacks(isCancelled, onProgress)
        try {
            nativeExtractZstdTar(
                archivePath = archiveFile.absolutePath,
                destDirPath = destDir.absolutePath,
                workers = clampedWorkers,
                callbackToken = token,
            )
        } finally {
            activeCallbacks.remove(token)
        }
    }

    /**
     * Invoked directly from `feather_extract_jni.c` on the calling thread.
     * Returns `true` to request immediate cancellation.
     */
    private fun dispatchProgress(
        token: Long,
        readBytes: Long,
        totalBytes: Long,
        entries: Int,
    ): Boolean {
        val cb = activeCallbacks[token] ?: return false
        if (cb.isCancelled()) return true
        cb.onProgress(readBytes, totalBytes, entries)
        return cb.isCancelled()
    }

    private external fun nativeExtractZstdTar(
        archivePath: String,
        destDirPath: String,
        workers: Int,
        callbackToken: Long,
    )
}
