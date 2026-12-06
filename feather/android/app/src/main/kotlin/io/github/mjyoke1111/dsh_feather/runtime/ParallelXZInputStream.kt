package io.github.mjyoke1111.dsh_feather.runtime

import java.io.File
import java.io.FilterInputStream
import java.io.IOException
import java.io.InputStream
import java.io.InterruptedIOException
import java.util.concurrent.ExecutionException
import java.util.concurrent.Executors
import java.util.concurrent.Future
import java.util.concurrent.TimeUnit
import org.tukaani.xz.BasicArrayCache
import org.tukaani.xz.MemoryLimitException
import org.tukaani.xz.SeekableFileInputStream
import org.tukaani.xz.SeekableInputStream
import org.tukaani.xz.SeekableXZInputStream
import org.tukaani.xz.XZInputStream

/**
 * Adaptive multi-core XZ block decoder for streaming tar extraction, keeping at
 * most [decoders.size] decoded blocks in memory at once. Automatically falls
 * back to sequential decoding for single-block archives, single-worker requests,
 * or tight dictionary memory limits.
 */
internal class ParallelXZInputStream private constructor(
    private val decoders: Array<SeekableXZInputStream>,
    private val sizes: IntArray,
    private val progress: LongArray,
    private val onProgress: (Long) -> Unit,
) : InputStream() {
    private val workers = Array(decoders.size) { i ->
        Executors.newSingleThreadExecutor { Thread(it, "feather-xz-$i") }
    }
    private val pending = ArrayDeque<Future<ByteArray>>(decoders.size)
    private val recycled = ArrayDeque<ByteArray>(decoders.size)
    private var nextBlock = 0
    private var consumed = 0
    private var current: ByteArray? = null
    private var offset = 0
    @Volatile private var closed = false

    init {
        fillPending()
    }

    private fun fillPending() {
        while (pending.size < workers.size && nextBlock < sizes.size) {
            submit()
        }
    }

    private fun acquireBuffer(size: Int): ByteArray? {
        for (i in recycled.indices) {
            if (recycled[i].size == size) {
                return recycled.removeAt(i)
            }
        }
        return null
    }

    private fun hasUpcomingSize(size: Int): Boolean {
        val limit = minOf(nextBlock + workers.size, sizes.size)
        for (i in nextBlock until limit) {
            if (sizes[i] == size) return true
        }
        return false
    }

    private fun submit() {
        if (nextBlock == sizes.size) return
        val block = nextBlock++
        val blockSize = sizes[block]
        val buffer = acquireBuffer(blockSize)
        val workerIndex = block % workers.size
        pending.addLast(
            workers[workerIndex].submit<ByteArray> {
                val decoder = decoders[workerIndex]
                decoder.seekToBlock(block)
                val bytes = buffer ?: ByteArray(blockSize)
                var at = 0
                while (at < bytes.size) {
                    if (closed) throw InterruptedIOException("xz decoding cancelled")
                    val read = decoder.read(bytes, at, minOf(READ_CHUNK_BYTES, bytes.size - at))
                    if (read < 0) throw IOException("truncated xz block")
                    at += read
                }
                bytes
            },
        )
    }

    override fun read(): Int {
        val one = ByteArray(1)
        return if (read(one, 0, 1) < 0) -1 else one[0].toInt() and 0xff
    }

    override fun read(bytes: ByteArray, off: Int, len: Int): Int {
        if (closed) throw IOException("xz stream closed")
        if (len == 0) return 0
        try {
            if (current == null) {
                fillPending()
                if (pending.isEmpty()) return -1
                current = pending.removeFirst().get()
                offset = 0
            }
            val block = current!!
            val count = minOf(len, block.size - offset)
            block.copyInto(bytes, off, offset, offset + count)
            offset += count
            if (offset == block.size) {
                current = null
                if (recycled.size < workers.size && hasUpcomingSize(block.size)) {
                    recycled.addLast(block)
                }
                onProgress(progress[consumed++])
                fillPending()
            }
            return count
        } catch (e: Throwable) {
            val cause = (e as? ExecutionException)?.cause ?: e
            try {
                close()
            } catch (cleanup: Throwable) {
                cause.addSuppressed(cleanup)
            }
            throw cause
        }
    }

    override fun close() {
        if (closed) return
        closed = true
        current = null
        recycled.clear()
        pending.clear()
        workers.forEach { it.shutdownNow() }
        var interrupted = false
        for (worker in workers) {
            try {
                worker.awaitTermination(1, TimeUnit.MINUTES)
            } catch (_: InterruptedException) {
                interrupted = true
            }
        }
        if (interrupted) Thread.currentThread().interrupt()
        var firstError: Throwable? = null
        for (decoder in decoders) {
            try {
                decoder.close()
            } catch (t: Throwable) {
                if (firstError == null) firstError = t else firstError.addSuppressed(t)
            }
        }
        if (firstError != null) throw firstError
    }

    companion object {
        const val MAX_WORKERS = 4
        private const val MIN_WORKERS = 2
        private const val READ_CHUNK_BYTES = 128 * 1024
        private const val MAX_BLOCK_BYTES = 24L * 1024 * 1024
        private const val DECODER_MEMORY_KIB = 32 * 1024

        fun workerCount(availableProcessors: Int = Runtime.getRuntime().availableProcessors()): Int =
            availableProcessors.coerceIn(MIN_WORKERS, MAX_WORKERS)

        fun openFile(
            file: File,
            onProgress: (Long) -> Unit = {},
            probeHeaders: Boolean = true,
            workersCount: Int = workerCount(),
        ): InputStream = open(
            factory = { SeekableFileInputStream(file) },
            onProgress = onProgress,
            probeHeaders = probeHeaders,
            workersCount = workersCount,
        )

        fun open(
            factory: () -> SeekableInputStream,
            onProgress: (Long) -> Unit = {},
            probeHeaders: Boolean = true,
            workersCount: Int = workerCount(),
        ): InputStream {
            val requestedWorkers = workersCount.coerceAtMost(MAX_WORKERS)
            if (requestedWorkers < MIN_WORKERS) {
                return sequential(factory, onProgress)
            }
            val opened = ArrayList<SeekableXZInputStream>(requestedWorkers)
            val cache = BasicArrayCache()
            try {
                val first = decoder(factory, cache)
                opened += first
                val count = first.blockCount
                if (count < 2 || (0 until count).any { first.getBlockSize(it) !in 1..MAX_BLOCK_BYTES }) {
                    closeAllQuietly(opened)
                    return sequential(factory, onProgress)
                }
                val sizes = IntArray(count) { first.getBlockSize(it).toInt() }
                val totalLen = factory().use { it.length() }
                val progress = LongArray(count) { block ->
                    if (block + 1 < count) first.getBlockCompPos(block + 1) else totalLen
                }
                if (probeHeaders) {
                    // Probe every block header before tar writes anything to disk.
                    repeat(count) { block ->
                        first.seekToBlock(block)
                        first.read()
                    }
                }
                val actualWorkers = minOf(requestedWorkers, count)
                repeat(actualWorkers - 1) {
                    opened += decoder(factory, cache)
                }
                return ParallelXZInputStream(opened.toTypedArray(), sizes, progress, onProgress)
            } catch (_: MemoryLimitException) {
                closeAllQuietly(opened)
                return sequential(factory, onProgress)
            } catch (e: Throwable) {
                for (d in opened) {
                    try {
                        d.close()
                    } catch (cleanup: Throwable) {
                        e.addSuppressed(cleanup)
                    }
                }
                throw e
            }
        }

        private fun closeAllQuietly(decoders: List<SeekableXZInputStream>) {
            for (d in decoders) {
                runCatching { d.close() }
            }
        }

        private fun decoder(factory: () -> SeekableInputStream, cache: BasicArrayCache): SeekableXZInputStream {
            val raw = factory()
            try {
                return SeekableXZInputStream(raw, DECODER_MEMORY_KIB, true, cache)
            } catch (e: Throwable) {
                try {
                    raw.close()
                } catch (cleanup: Exception) {
                    e.addSuppressed(cleanup)
                }
                throw e
            }
        }

        private fun sequential(factory: () -> SeekableInputStream, onProgress: (Long) -> Unit): InputStream {
            val counting = object : FilterInputStream(factory()) {
                var count = 0L
                override fun read(): Int = `in`.read().also { if (it >= 0) onProgress(++count) }
                override fun read(b: ByteArray, off: Int, len: Int): Int = `in`.read(b, off, len).also {
                    if (it > 0) {
                        count += it
                        onProgress(count)
                    }
                }
            }
            try {
                return XZInputStream(counting)
            } catch (e: Throwable) {
                try {
                    counting.close()
                } catch (cleanup: Exception) {
                    e.addSuppressed(cleanup)
                }
                throw e
            }
        }
    }
}
