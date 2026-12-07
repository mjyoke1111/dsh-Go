package io.github.mjyoke1111.dsh_feather.runtime

import android.app.ActivityManager
import android.content.Context
import android.net.ConnectivityManager
import android.os.Process as AndroidProcess
import android.system.Os
import android.system.OsConstants
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.FilterInputStream
import java.io.IOException
import java.io.InputStream
import java.io.RandomAccessFile
import java.net.HttpURLConnection
import java.net.Inet4Address
import java.net.InetAddress
import java.net.URL
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.StandardCopyOption
import java.nio.file.attribute.PosixFilePermission
import java.security.MessageDigest
import java.util.EnumSet
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.Future
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference
import java.util.concurrent.locks.ReentrantLock
import java.util.zip.GZIPInputStream
import kotlin.concurrent.withLock

/**
 * Downloads, SHA-256 verifies, extracts, and initializes the pinned standalone
 * arm64-v8a DSH runtime under `filesDir/runtime/`.
 *
 * Uses dynamic-chunk parallel HTTP Range downloads with pipelined in-order SHA-256
 * hashing for large Range-capable payloads, falling back seamlessly to resumable
 * single-stream downloads for small files or non-Range servers. Dispatches `.tar.zst`
 * archives to the native C/JNI Zstandard + multi-threaded POSIX tar extractor
 * (`NativeExtractor`) while preserving `.tar.xz` (`ParallelXZInputStream` + `TarExtractor`)
 * and `.tar.gz` compatibility. Immediately deletes the archive after extraction so
 * flash storage is never wasted.
 */
class FeatherRuntimeDownloader(
    private val manifestUrl: String = MANIFEST_URL,
    private val manifestSha256: String = MANIFEST_SHA256,
    private val rootfsUrl: String = ROOTFS_URL,
    private val rootfsSha256: String = ROOTFS_SHA256,
    private val rootfsSizeBytes: Long = ROOTFS_SIZE_BYTES,
    private val segmentedThresholdBytes: Long = DEFAULT_SEGMENTED_THRESHOLD_BYTES,
    private val segmentSizeBytes: Long = DEFAULT_SEGMENT_SIZE_BYTES,
    private val maxSegmentWorkers: Int = DEFAULT_MAX_SEGMENT_WORKERS,
    private val maxRetries: Int = DEFAULT_MAX_RETRIES,
    private val retryBaseDelayMs: Long = DEFAULT_RETRY_BASE_DELAY_MS,
) {
    private class HttpStatusException(val statusCode: Int, message: String) : IOException(message)
    /**
     * Full on-demand install pipeline:
     * 1. Download & verify `manifest.json`
     * 2. Check free storage space & native extractor availability (for `.tar.zst`)
     * 3. Download & verify rootfs archive (parallel segmented or resumable stream)
     * 4. Extract via `NativeExtractor` (`.tar.zst`) or `ParallelXZInputStream` + `TarExtractor` (`.tar.xz`)
     * 5. Delete archive immediately
     * 6. Configure `/etc/resolv.conf`, `/etc/passwd`, `/etc/group`, `/data/ws`, `/root/workspace`
     * 7. Atomically swap `staging` -> `rootfs` and write `manifest.json` + `rootfs.version`
     */
    fun install(
        context: Context,
        onDownloadProgress: (downloadedBytes: Long, totalBytes: Long) -> Unit = { _, _ -> },
        onExtractProgress: (processedBytes: Long, totalBytes: Long) -> Unit = { _, _ -> },
        onLog: (String) -> Unit = {},
        isCancelled: () -> Boolean = { false },
    ): FeatherManifest {
        val baseDir = runtimeDir(context).apply { mkdirs() }
        val staging = File(baseDir, "staging")
        val retired = File(baseDir, "rootfs.old")
        val manifestTemp = File(baseDir, "manifest.json.download")
        var archiveFile: File? = null

        deleteRecursivelySafely(staging)
        deleteRecursivelySafely(retired)
        manifestTemp.delete()

        try {
            onLog("[feather] downloading manifest ($RELEASE_TAG)")
            downloadFile(
                urlString = manifestUrl,
                targetFile = manifestTemp,
                expectedSha256 = manifestSha256,
                fallbackTotalBytes = 0L,
                onProgress = { _, _ -> },
                isCancelled = isCancelled,
                resumable = false,
            )
            val manifest = FeatherManifest.load(manifestTemp)
            onLog("[feather] manifest verified: ${manifest.runtimeVersion} (dsh ${manifest.dshVersion}, node ${manifest.nodeVersion})")

            val archiveName = manifest.rootfsAsset
            val targetArchive = File(baseDir, archiveName)
            archiveFile = targetArchive
            val archivePart = rootfsPartFile(baseDir, archiveName, rootfsSha256)
            val archiveState = segmentStateFile(archivePart)
            targetArchive.delete()
            cleanupStaleRootfsParts(baseDir, archiveName, archivePart.name, archiveState.name)

            val expectedArchiveBytes = manifest.rootfsBytes.takeIf { it > 0L } ?: rootfsSizeBytes
            val expectedUncompressed = manifest.uncompressedBytes.takeIf { it > 0L } ?: DEFAULT_UNCOMPRESSED_BYTES
            val existingPartBytes = if (archivePart.isFile) {
                archivePart.length().coerceIn(0L, expectedArchiveBytes)
            } else {
                0L
            }
            val existingResumedBytes = if (archiveState.isFile) {
                val state = loadSegmentState(archiveState)
                if (state != null && archivePart.isFile && archivePart.length() == state.totalBytes) {
                    state.completedBytes().coerceIn(0L, expectedArchiveBytes)
                } else {
                    0L
                }
            } else {
                existingPartBytes
            }
            val requiredBytes = (expectedArchiveBytes - existingResumedBytes) + (expectedUncompressed * 115L / 100L)
            val freeBytes = baseDir.usableSpace
            if (freeBytes < requiredBytes) {
                throw IOException(
                    "Insufficient storage: need ${requiredBytes / (1024 * 1024)} MB free, " +
                        "only ${freeBytes / (1024 * 1024)} MB available",
                )
            }

            // Cross-check pinned SHA-256 against manifest digest if manifest provides one.
            val manifestDigest = manifest.rootfsSha256
            if (manifestDigest != null && !manifestDigest.equals(rootfsSha256, ignoreCase = true)) {
                throw IOException("Manifest rootfs SHA-256 does not match pinned release checksum")
            }

            // Fail fast before downloading if a .tar.zst runtime requires NativeExtractor and it is unavailable.
            if (manifest.primaryArchive.isZstd && !NativeExtractor.isAvailable) {
                throw IOException(
                    "Native Zstandard extractor (libfeather_extract.so) is unavailable on this device; " +
                        "cannot install $archiveName",
                )
            }

            if (existingResumedBytes > 0L) {
                onLog(
                    "[feather] resuming rootfs download from " +
                        "${existingResumedBytes / (1024 * 1024)} / ${expectedArchiveBytes / (1024 * 1024)} MB",
                )
            } else {
                onLog("[feather] downloading rootfs (${expectedArchiveBytes / (1024 * 1024)} MB)")
            }
            downloadFile(
                urlString = rootfsUrl,
                targetFile = targetArchive,
                expectedSha256 = rootfsSha256,
                fallbackTotalBytes = expectedArchiveBytes,
                onProgress = onDownloadProgress,
                isCancelled = isCancelled,
                resumable = true,
                partFile = archivePart,
            )
            if (isCancelled()) throw IOException("Installation cancelled")
            val archiveLength = targetArchive.length().takeIf { it > 0L } ?: expectedArchiveBytes
            onLog("[feather] rootfs SHA-256 verified ($archiveLength bytes); extracting")

            val totalMemBytes = runCatching {
                val am = context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
                val info = ActivityManager.MemoryInfo()
                am.getMemoryInfo(info)
                info.totalMem.takeIf { it > 0L }
            }.getOrNull()
            extractArchive(
                archiveFile = targetArchive,
                staging = staging,
                totalMemoryBytes = totalMemBytes,
                onExtractProgress = onExtractProgress,
                onLog = onLog,
                isCancelled = isCancelled,
            )
            onLog("[feather] extraction complete; removing archive to reclaim flash")

            // Delete archive immediately after extraction before guest setup & activation.
            targetArchive.delete()
            archivePart.delete()
            archiveState.delete()

            configureGuestRootfs(context, staging, onLog)
            activateRootfs(baseDir, staging, manifestTemp, manifest.runtimeVersion)
            onLog("[feather] runtime activated: ${manifest.runtimeVersion}")
            return manifest
        } catch (e: Throwable) {
            deleteRecursivelySafely(staging)
            manifestTemp.delete()
            throw e
        } finally {
            archiveFile?.delete()
        }
    }

    /**
     * Extracts [archiveFile] into [staging], dispatching `.tar.zst` to the native
     * C/JNI Zstandard extractor while keeping `.tar.xz` (`ParallelXZInputStream` +
     * `TarExtractor`) and `.tar.gz` (`GZIPInputStream` + `TarExtractor`) intact.
     */
    internal fun extractArchive(
        archiveFile: File,
        staging: File,
        totalMemoryBytes: Long? = null,
        onExtractProgress: (processedBytes: Long, totalBytes: Long) -> Unit = { _, _ -> },
        onLog: (String) -> Unit = {},
        isCancelled: () -> Boolean = { false },
        nativeAvailable: () -> Boolean = { NativeExtractor.isAvailable },
        nativeExtract: (
            archiveFile: File,
            destDir: File,
            workers: Int,
            isCancelled: () -> Boolean,
            onProgress: (readBytes: Long, totalBytes: Long, entries: Int) -> Unit,
        ) -> Unit = NativeExtractor::extractZstdTar,
        nativeWorkers: () -> Int = NativeExtractor::defaultWorkerCount,
    ) {
        if (isCancelled()) throw IOException("Installation cancelled")
        val archiveLength = archiveFile.length().coerceAtLeast(1L)
        staging.mkdirs()

        when {
            archiveFile.name.endsWith(".tar.zst", ignoreCase = true) -> {
                if (!nativeAvailable()) {
                    throw IOException(
                        "Native Zstandard extractor (libfeather_extract.so) is unavailable; " +
                            "cannot extract ${archiveFile.name}",
                    )
                }
                val workers = nativeWorkers().coerceAtLeast(1)
                onLog("[feather] extracting ${archiveFile.name} via native Zstd extractor ($workers workers)")
                var lastReported = -1L
                nativeExtract(
                    archiveFile,
                    staging,
                    workers,
                    isCancelled,
                ) { readBytes, totalBytes, _ ->
                    val effectiveTotal = totalBytes.takeIf { it > 0L } ?: archiveLength
                    val clamped = readBytes.coerceIn(0L, effectiveTotal)
                    if (lastReported < 0L ||
                        clamped - lastReported >= EXTRACT_PROGRESS_INTERVAL_BYTES ||
                        clamped >= effectiveTotal
                    ) {
                        lastReported = clamped
                        onExtractProgress(clamped, effectiveTotal)
                    }
                }
                if (isCancelled()) throw IOException("Installation cancelled")
                if (lastReported < archiveLength) {
                    onExtractProgress(archiveLength, archiveLength)
                }
            }
            archiveFile.name.endsWith(".tar.xz", ignoreCase = true) -> {
                var lastReported = 0L
                val reportExtract: (Long) -> Unit = { read ->
                    if (isCancelled()) throw IOException("Installation cancelled")
                    val clamped = read.coerceIn(0L, archiveLength)
                    if (clamped - lastReported >= EXTRACT_PROGRESS_INTERVAL_BYTES || clamped >= archiveLength) {
                        lastReported = clamped
                        onExtractProgress(clamped, archiveLength)
                    }
                }
                val xzWorkers = ParallelXZInputStream.workerCount(totalMemoryBytes = totalMemoryBytes)
                onLog("[feather] extracting ${archiveFile.name} via XZ stream extractor ($xzWorkers workers)")
                ParallelXZInputStream.openFile(
                    file = archiveFile,
                    onProgress = reportExtract,
                    probeHeaders = false,
                    workersCount = xzWorkers,
                ).use { decoded ->
                    TarExtractor(staging).extractDecoded(decoded)
                }
                onExtractProgress(archiveLength, archiveLength)
            }
            archiveFile.name.endsWith(".tar.gz", ignoreCase = true) -> {
                var lastReported = 0L
                val reportExtract: (Long) -> Unit = { read ->
                    if (isCancelled()) throw IOException("Installation cancelled")
                    val clamped = read.coerceIn(0L, archiveLength)
                    if (clamped - lastReported >= EXTRACT_PROGRESS_INTERVAL_BYTES || clamped >= archiveLength) {
                        lastReported = clamped
                        onExtractProgress(clamped, archiveLength)
                    }
                }
                onLog("[feather] extracting ${archiveFile.name} via GZIP stream extractor")
                GZIPInputStream(
                    CountingInputStream(
                        BufferedInputStream(FileInputStream(archiveFile), IO_BUFFER_SIZE),
                        reportExtract,
                    ),
                    IO_BUFFER_SIZE,
                ).use { decoded ->
                    TarExtractor(staging).extractDecoded(decoded)
                }
                onExtractProgress(archiveLength, archiveLength)
            }
            else -> throw IOException("Unsupported runtime archive format: ${archiveFile.name}")
        }
    }

    private class CountingInputStream(
        input: InputStream,
        private val onCount: (Long) -> Unit,
    ) : FilterInputStream(input) {
        private var count = 0L

        override fun read(): Int {
            val b = super.read()
            if (b >= 0) {
                count++
                onCount(count)
            }
            return b
        }

        override fun read(b: ByteArray, off: Int, len: Int): Int {
            val n = super.read(b, off, len)
            if (n > 0) {
                count += n
                onCount(count)
            }
            return n
        }
    }

    /**
     * Downloads [urlString] into [partFile], verifying SHA-256 and atomically moving
     * into [targetFile] upon verification. Uses dynamic-chunk parallel HTTP Range workers
     * for large Range-capable files and single-stream resumable downloads otherwise.
     */
    internal fun downloadFile(
        urlString: String,
        targetFile: File,
        expectedSha256: String?,
        fallbackTotalBytes: Long,
        onProgress: (downloadedBytes: Long, totalBytes: Long) -> Unit,
        isCancelled: () -> Boolean = { false },
        resumable: Boolean = false,
        partFile: File = File(targetFile.parentFile, "${targetFile.name}.part"),
    ) {
        targetFile.parentFile?.mkdirs()
        val stateFile = segmentStateFile(partFile)
        if (!resumable) {
            partFile.delete()
            stateFile.delete()
        } else {
            if (partFile.exists() && !partFile.isFile) {
                deleteRecursivelySafely(partFile)
            }
            if (stateFile.exists() && !stateFile.isFile) {
                deleteRecursivelySafely(stateFile)
            }
        }

        val activeConnections = ConcurrentHashMap.newKeySet<HttpURLConnection>()
        val hasLegacyUnstatedPart = partFile.isFile && partFile.length() > 0L && !stateFile.isFile
        val shouldTrySegmented = resumable &&
            !hasLegacyUnstatedPart &&
            segmentSizeBytes > 0L &&
            maxSegmentWorkers >= 2 &&
            (stateFile.isFile || (segmentedThresholdBytes > 0L && fallbackTotalBytes >= segmentedThresholdBytes))

        if (shouldTrySegmented) {
            val probe = probeSegmentedTarget(urlString, isCancelled, activeConnections)
            if (probe != null &&
                probe.supportsRanges &&
                probe.totalBytes >= segmentedThresholdBytes &&
                probe.totalBytes > segmentSizeBytes
            ) {
                downloadSegmented(
                    initialUrl = urlString,
                    probe = probe,
                    targetFile = targetFile,
                    partFile = partFile,
                    stateFile = stateFile,
                    expectedSha256 = expectedSha256,
                    onProgress = onProgress,
                    isCancelled = isCancelled,
                    activeConnections = activeConnections,
                )
                return
            }
            stateFile.delete()
        }

        downloadSingleStream(
            urlString = urlString,
            targetFile = targetFile,
            partFile = partFile,
            expectedSha256 = expectedSha256,
            fallbackTotalBytes = fallbackTotalBytes,
            onProgress = onProgress,
            isCancelled = isCancelled,
            resumable = resumable,
            activeConnections = activeConnections,
        )
    }

    private data class ProbeResult(
        val resolvedUrl: String,
        val totalBytes: Long,
        val etag: String?,
        val supportsRanges: Boolean,
    )

    private fun probeSegmentedTarget(
        urlString: String,
        isCancelled: () -> Boolean,
        activeConnections: MutableSet<HttpURLConnection>,
    ): ProbeResult? {
        val attempts = maxRetries.coerceAtLeast(1)
        var lastError: Throwable? = null
        for (attempt in 0 until attempts) {
            if (isCancelled()) throw IOException("Installation cancelled")
            // 1. Try lightweight HEAD request first.
            val headResult = runCatching {
                var conn: HttpURLConnection? = null
                try {
                    conn = openWithRedirects(
                        initialUrl = urlString,
                        method = "HEAD",
                        allowStatusCodes = setOf(405, 501),
                        isCancelled = isCancelled,
                        activeConnections = activeConnections,
                    )
                    val code = conn.responseCode
                    if (code in 200..299) {
                        val total = conn.contentLengthLong
                        val acceptRanges = conn.getHeaderField("Accept-Ranges")
                        val etag = conn.getHeaderField("ETag")?.trim()?.takeIf { it.isNotEmpty() }
                        val finalUrl = conn.url.toString()
                        if (total > 0L && acceptRanges?.equals("bytes", ignoreCase = true) == true) {
                            return@runCatching ProbeResult(
                                resolvedUrl = finalUrl,
                                totalBytes = total,
                                etag = etag,
                                supportsRanges = true,
                            )
                        }
                    }
                    null
                } finally {
                    if (conn != null) {
                        activeConnections.remove(conn)
                        conn.disconnect()
                    }
                }
            }
            val headErr = headResult.exceptionOrNull()
            if (headErr != null && isFatalSecurityOrCancelError(headErr, isCancelled)) {
                throw headErr
            }
            headResult.getOrNull()?.let { return it }

            if (isCancelled()) throw IOException("Installation cancelled")
            // 2. Fallback to GET Range: bytes=0-0 for servers that reject HEAD or omit Accept-Ranges on HEAD.
            var conn: HttpURLConnection? = null
            try {
                conn = openWithRedirects(
                    initialUrl = urlString,
                    method = "GET",
                    rangeHeader = "bytes=0-0",
                    isCancelled = isCancelled,
                    activeConnections = activeConnections,
                )
                val code = conn.responseCode
                val etag = conn.getHeaderField("ETag")?.trim()?.takeIf { it.isNotEmpty() }
                val finalUrl = conn.url.toString()
                if (code == HttpURLConnection.HTTP_PARTIAL) {
                    val parsed = parseContentRange(conn.getHeaderField("Content-Range"))
                    runCatching { conn.inputStream.use { it.read() } }
                    if (parsed != null && parsed.start == 0L && parsed.end == 0L &&
                        parsed.totalLength != null && parsed.totalLength > 0L
                    ) {
                        return ProbeResult(
                            resolvedUrl = finalUrl,
                            totalBytes = parsed.totalLength,
                            etag = etag,
                            supportsRanges = true,
                        )
                    }
                    return null
                }
                return ProbeResult(
                    resolvedUrl = finalUrl,
                    totalBytes = conn.contentLengthLong.coerceAtLeast(0L),
                    etag = etag,
                    supportsRanges = false,
                )
            } catch (e: Throwable) {
                lastError = e
                if (isNonRetryableDownloadError(e, isCancelled)) {
                    throw e
                }
                if (attempt + 1 < attempts) {
                    sleepBackoff(attempt, isCancelled)
                }
            } finally {
                if (conn != null) {
                    activeConnections.remove(conn)
                    conn.disconnect()
                }
            }
        }
        throw lastError ?: IOException("Failed probing segmented download target: $urlString")
    }

    private fun isFatalSecurityOrCancelError(e: Throwable, isCancelled: () -> Boolean): Boolean {
        if (isCancelled()) return true
        val msg = e.message.orEmpty()
        return msg.contains("HTTPS to HTTP", ignoreCase = true) ||
            msg.contains("unsupported scheme", ignoreCase = true) ||
            msg.contains("Installation cancelled", ignoreCase = true)
    }

    private fun isNonRetryableDownloadError(e: Throwable, isCancelled: () -> Boolean): Boolean {
        if (isFatalSecurityOrCancelError(e, isCancelled)) return true
        if (e is HttpStatusException && e.statusCode in 400..499 && e.statusCode != 408 && e.statusCode != 429) {
            return true
        }
        val msg = e.message.orEmpty()
        return msg.contains("Checksum mismatch", ignoreCase = true) ||
            msg.contains("Content-Range", ignoreCase = true) ||
            msg.contains("Too many redirects", ignoreCase = true) ||
            msg.contains("redirect missing Location", ignoreCase = true)
    }

    private fun downloadSegmented(
        initialUrl: String,
        probe: ProbeResult,
        targetFile: File,
        partFile: File,
        stateFile: File,
        expectedSha256: String?,
        onProgress: (downloadedBytes: Long, totalBytes: Long) -> Unit,
        isCancelled: () -> Boolean,
        activeConnections: MutableSet<HttpURLConnection>,
    ) {
        val totalBytes = probe.totalBytes
        val chunkSize = segmentSizeBytes
        val numChunksLong = (totalBytes + chunkSize - 1L) / chunkSize
        if (numChunksLong <= 0L || numChunksLong > Int.MAX_VALUE.toLong()) {
            throw IOException("Invalid chunk count for segmented download: $numChunksLong")
        }
        val numChunks = numChunksLong.toInt()
        val expectedSha = expectedSha256.orEmpty()

        val loadedState = loadSegmentState(stateFile)
        val canResume = loadedState != null &&
            loadedState.totalBytes == totalBytes &&
            loadedState.segmentSize == chunkSize &&
            loadedState.completed.size == numChunks &&
            loadedState.expectedSha256.equals(expectedSha, ignoreCase = true) &&
            (probe.etag == null || loadedState.etag == null || loadedState.etag == probe.etag) &&
            partFile.isFile &&
            partFile.length() == totalBytes

        val completed = if (canResume) loadedState.completed.copyOf() else BooleanArray(numChunks)
        val stateLock = ReentrantLock()
        val stateChanged = stateLock.newCondition()
        val aborted = AtomicBoolean(false)
        val workersDone = AtomicBoolean(false)
        val firstError = AtomicReference<Throwable?>(null)
        val hasherError = AtomicReference<Throwable?>(null)
        val currentUrl = AtomicReference(probe.resolvedUrl)
        val resolveLock = Any()
        val doneLatch = CountDownLatch(1)

        var alreadyDone = 0L
        val pendingQueue = ConcurrentLinkedQueue<Int>()
        for (idx in 0 until numChunks) {
            if (completed[idx]) {
                val start = idx.toLong() * chunkSize
                val end = minOf(start + chunkSize - 1L, totalBytes - 1L)
                alreadyDone += (end - start + 1L)
            } else {
                pendingQueue.add(idx)
            }
        }

        val totalDownloaded = AtomicLong(alreadyDone)
        val lastReported = AtomicLong(alreadyDone)
        val digest = if (expectedSha256 != null) MessageDigest.getInstance("SHA-256") else null

        val raf = RandomAccessFile(partFile, "rw")
        var cancelWatcher: Thread? = null
        var hasherThread: Thread? = null
        var pool: ExecutorService? = null
        var completedNormally = false
        try {
            if (!canResume || raf.length() != totalBytes) {
                raf.setLength(totalBytes)
                persistSegmentState(
                    stateFile = stateFile,
                    totalBytes = totalBytes,
                    segmentSize = chunkSize,
                    etag = probe.etag,
                    expectedSha256 = expectedSha,
                    completed = completed,
                )
            }
            val channel = raf.channel

            if (alreadyDone > 0L) {
                onProgress(alreadyDone, totalBytes)
            }

            // Watch cancellation flag and immediately disconnect all active sockets.
            cancelWatcher = Thread({
                while (!doneLatch.await(CANCEL_POLL_MS, TimeUnit.MILLISECONDS)) {
                    if (isCancelled()) {
                        aborted.set(true)
                        firstError.compareAndSet(null, IOException("Installation cancelled"))
                        cancelConnections(activeConnections)
                        stateLock.withLock { stateChanged.signalAll() }
                        break
                    }
                }
            }, "feather-dl-cancel").apply {
                isDaemon = true
                start()
            }

            // Pipelined in-order SHA-256 hasher: hashes completed chunks 0..k concurrently
            // with network workers so post-download verification stalls ~0 ms.
            hasherThread = if (digest != null) {
                Thread({
                    try {
                        val hashBuf = ByteArray(IO_BUFFER_SIZE)
                        var nextChunk = 0
                        while (nextChunk < numChunks && !aborted.get() && !isCancelled()) {
                            val ready = stateLock.withLock {
                                while (!completed[nextChunk] && !aborted.get() && !workersDone.get()) {
                                    stateChanged.await(200L, TimeUnit.MILLISECONDS)
                                }
                                !aborted.get() && completed[nextChunk]
                            }
                            if (!ready) {
                                if (aborted.get() || workersDone.get()) break
                                continue
                            }
                            val chunkStart = nextChunk.toLong() * chunkSize
                            val chunkEnd = minOf(chunkStart + chunkSize - 1L, totalBytes - 1L)
                            var pos = chunkStart
                            while (pos <= chunkEnd && !aborted.get() && !isCancelled()) {
                                val toRead = minOf(hashBuf.size.toLong(), chunkEnd - pos + 1L).toInt()
                                val bb = ByteBuffer.wrap(hashBuf, 0, toRead)
                                var readTotal = 0
                                while (readTotal < toRead) {
                                    val r = channel.read(bb, pos + readTotal)
                                    if (r < 0) throw IOException("Unexpected EOF hashing chunk $nextChunk")
                                    readTotal += r
                                }
                                digest.update(hashBuf, 0, toRead)
                                pos += toRead
                            }
                            nextChunk++
                        }
                    } catch (t: Throwable) {
                        hasherError.compareAndSet(null, t)
                        aborted.set(true)
                        cancelConnections(activeConnections)
                    }
                }, "feather-dl-sha256").apply {
                    isDaemon = true
                    start()
                }
            } else {
                null
            }

            val workerCount = if (pendingQueue.isEmpty()) {
                0
            } else {
                minOf(maxSegmentWorkers.coerceIn(1, MAX_ALLOWED_SEGMENT_WORKERS), pendingQueue.size)
            }
            pool = if (workerCount > 0) {
                val idGen = AtomicLong(0L)
                Executors.newFixedThreadPool(workerCount) { r ->
                    Thread(r, "feather-dl-${idGen.getAndIncrement()}").apply { isDaemon = true }
                }
            } else {
                null
            }

            val activePool = pool
            if (activePool != null) {
                val futures = ArrayList<Future<*>>(workerCount)
                repeat(workerCount) {
                    futures += activePool.submit {
                        val buf = ByteArray(SEGMENT_IO_BUFFER_SIZE)
                        while (!aborted.get() && !isCancelled()) {
                            val chunkIdx = pendingQueue.poll() ?: break
                            try {
                                downloadChunkWithRetry(
                                    initialUrl = initialUrl,
                                    currentUrl = currentUrl,
                                    resolveLock = resolveLock,
                                    chunkIdx = chunkIdx,
                                    chunkSize = chunkSize,
                                    totalBytes = totalBytes,
                                    channel = channel,
                                    buf = buf,
                                    totalDownloaded = totalDownloaded,
                                    lastReported = lastReported,
                                    onProgress = onProgress,
                                    aborted = aborted,
                                    isCancelled = isCancelled,
                                    activeConnections = activeConnections,
                                )
                                stateLock.withLock {
                                    completed[chunkIdx] = true
                                    persistSegmentState(
                                        stateFile = stateFile,
                                        totalBytes = totalBytes,
                                        segmentSize = chunkSize,
                                        etag = probe.etag,
                                        expectedSha256 = expectedSha,
                                        completed = completed,
                                    )
                                    stateChanged.signalAll()
                                }
                            } catch (t: Throwable) {
                                firstError.compareAndSet(null, t)
                                aborted.set(true)
                                cancelConnections(activeConnections)
                                stateLock.withLock { stateChanged.signalAll() }
                                break
                            }
                        }
                    }
                }
                for (future in futures) {
                    runCatching { future.get() }
                }
            }
            completedNormally = true
        } finally {
            if (!completedNormally) {
                aborted.set(true)
                cancelConnections(activeConnections)
            }
            val activePool = pool
            if (activePool != null) {
                if (aborted.get()) activePool.shutdownNow() else activePool.shutdown()
                var interrupted = false
                try {
                    if (!activePool.awaitTermination(1, TimeUnit.MINUTES)) {
                        activePool.shutdownNow()
                        activePool.awaitTermination(10, TimeUnit.SECONDS)
                    }
                } catch (_: InterruptedException) {
                    interrupted = true
                    activePool.shutdownNow()
                }
                if (interrupted) Thread.currentThread().interrupt()
            }
            workersDone.set(true)
            stateLock.withLock { stateChanged.signalAll() }
            val activeHasher = hasherThread
            if (activeHasher != null) {
                try {
                    activeHasher.join()
                } catch (_: InterruptedException) {
                    Thread.currentThread().interrupt()
                }
            }
            doneLatch.countDown()
            val activeWatcher = cancelWatcher
            if (activeWatcher != null) {
                try {
                    activeWatcher.join(2_000L)
                } catch (_: InterruptedException) {
                    Thread.currentThread().interrupt()
                }
            }
            runCatching { raf.close() }
        }

        val error = firstError.get() ?: hasherError.get()
        if (error != null) {
            throw error
        }
        if (isCancelled()) {
            throw IOException("Installation cancelled")
        }
        if (!completed.all { it }) {
            throw IOException("Incomplete segmented download for ${targetFile.name}")
        }

        if (digest != null) {
            val actualHex = bytesToHex(digest.digest())
            if (!expectedSha256!!.equals(actualHex, ignoreCase = true)) {
                partFile.delete()
                stateFile.delete()
                throw IOException(
                    "Checksum mismatch for ${targetFile.name}: expected $expectedSha256, got $actualHex",
                )
            }
        }

        onProgress(totalBytes, totalBytes)
        stateFile.delete()
        moveAtomically(partFile, targetFile)
    }

    private fun downloadChunkWithRetry(
        initialUrl: String,
        currentUrl: AtomicReference<String>,
        resolveLock: Any,
        chunkIdx: Int,
        chunkSize: Long,
        totalBytes: Long,
        channel: FileChannel,
        buf: ByteArray,
        totalDownloaded: AtomicLong,
        lastReported: AtomicLong,
        onProgress: (Long, Long) -> Unit,
        aborted: AtomicBoolean,
        isCancelled: () -> Boolean,
        activeConnections: MutableSet<HttpURLConnection>,
    ) {
        val start = chunkIdx.toLong() * chunkSize
        val end = minOf(start + chunkSize - 1L, totalBytes - 1L)
        val expectedLen = end - start + 1L
        val attempts = maxRetries.coerceAtLeast(1)
        var lastError: Throwable? = null

        for (attempt in 0 until attempts) {
            if (aborted.get() || isCancelled()) throw IOException("Installation cancelled")
            val urlUsed = currentUrl.get()
            var countedBytes = 0L
            var conn: HttpURLConnection? = null
            try {
                conn = openWithRedirects(
                    initialUrl = urlUsed,
                    method = "GET",
                    rangeHeader = "bytes=$start-$end",
                    allowStatusCodes = setOf(
                        HttpURLConnection.HTTP_UNAUTHORIZED,
                        HttpURLConnection.HTTP_FORBIDDEN,
                    ),
                    isCancelled = { aborted.get() || isCancelled() },
                    activeConnections = activeConnections,
                )
                val code = conn.responseCode
                if (code == HttpURLConnection.HTTP_UNAUTHORIZED || code == HttpURLConnection.HTTP_FORBIDDEN) {
                    activeConnections.remove(conn)
                    conn.disconnect()
                    conn = null
                    // Re-resolve initialUrl once under lock (e.g. GitHub Release -> Azure Blob SAS expiry).
                    synchronized(resolveLock) {
                        if (currentUrl.get() == urlUsed && !aborted.get() && !isCancelled()) {
                            val refreshed = probeSegmentedTarget(
                                initialUrl,
                                { aborted.get() || isCancelled() },
                                activeConnections,
                            )
                            if (refreshed != null && refreshed.supportsRanges && refreshed.totalBytes == totalBytes) {
                                currentUrl.set(refreshed.resolvedUrl)
                            }
                        }
                    }
                    lastError = IOException("HTTP $code downloading chunk $chunkIdx from $urlUsed")
                    if (attempt + 1 < attempts) {
                        sleepBackoff(attempt) { aborted.get() || isCancelled() }
                        continue
                    }
                    throw lastError
                }

                if (code != HttpURLConnection.HTTP_PARTIAL) {
                    throw IOException("Expected HTTP 206 for chunk $chunkIdx, got HTTP $code")
                }
                val rangeHeader = conn.getHeaderField("Content-Range")
                val parsed = parseContentRange(rangeHeader)
                if (parsed == null ||
                    parsed.start != start ||
                    parsed.end != end ||
                    (parsed.totalLength != null && parsed.totalLength != totalBytes)
                ) {
                    throw IOException(
                        "Invalid or mismatched Content-Range for chunk $chunkIdx " +
                            "(expected $start-$end/$totalBytes, got ${rangeHeader ?: "<missing>"})",
                    )
                }

                var writePos = start
                var readForChunk = 0L
                conn.inputStream.use { input ->
                    while (readForChunk < expectedLen) {
                        if (aborted.get() || isCancelled()) throw IOException("Installation cancelled")
                        val maxRead = minOf(buf.size.toLong(), expectedLen - readForChunk).toInt()
                        val n = input.read(buf, 0, maxRead)
                        if (n < 0) break
                        if (n == 0) continue
                        val bb = ByteBuffer.wrap(buf, 0, n)
                        while (bb.hasRemaining()) {
                            val written = channel.write(bb, writePos)
                            if (written <= 0) throw IOException("Short channel write at offset $writePos")
                            writePos += written
                        }
                        readForChunk += n
                        countedBytes += n
                        val now = totalDownloaded.addAndGet(n.toLong())
                        val prev = lastReported.get()
                        if (now - prev >= PROGRESS_INTERVAL_BYTES && lastReported.compareAndSet(prev, now)) {
                            onProgress(minOf(now, totalBytes), totalBytes)
                        }
                    }
                }
                if (readForChunk != expectedLen) {
                    throw IOException(
                        "Incomplete chunk $chunkIdx: received $readForChunk of $expectedLen bytes",
                    )
                }
                return
            } catch (e: Throwable) {
                if (countedBytes > 0L) {
                    totalDownloaded.addAndGet(-countedBytes)
                }
                lastError = e
                if (aborted.get() || isNonRetryableDownloadError(e, isCancelled)) {
                    throw e
                }
                if (attempt + 1 < attempts) {
                    sleepBackoff(attempt) { aborted.get() || isCancelled() }
                }
            } finally {
                if (conn != null) {
                    activeConnections.remove(conn)
                    conn.disconnect()
                }
            }
        }
        throw lastError ?: IOException("Failed downloading chunk $chunkIdx")
    }

    private fun sleepBackoff(attempt: Int, isCancelled: () -> Boolean) {
        val base = retryBaseDelayMs.coerceAtLeast(0L)
        if (base == 0L) {
            if (isCancelled()) throw IOException("Installation cancelled")
            return
        }
        val shift = attempt.coerceIn(0, 10)
        var remaining = minOf(base * (1L shl shift), MAX_RETRY_DELAY_MS)
        while (remaining > 0L) {
            if (isCancelled()) throw IOException("Installation cancelled")
            val step = minOf(remaining, CANCEL_POLL_MS)
            try {
                Thread.sleep(step)
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
                throw IOException("Installation cancelled")
            }
            remaining -= step
        }
        if (isCancelled()) throw IOException("Installation cancelled")
    }

    private fun downloadSingleStream(
        urlString: String,
        targetFile: File,
        partFile: File,
        expectedSha256: String?,
        fallbackTotalBytes: Long,
        onProgress: (downloadedBytes: Long, totalBytes: Long) -> Unit,
        isCancelled: () -> Boolean,
        resumable: Boolean,
        activeConnections: MutableSet<HttpURLConnection>,
    ) {
        val attempts = maxRetries.coerceAtLeast(1)
        var retryAttempt = 0
        var allowResume = resumable
        while (true) {
            if (isCancelled()) throw IOException("Installation cancelled")
            val existingBytes = if (allowResume && partFile.isFile) partFile.length() else 0L
            var connection: HttpURLConnection? = null
            var deletePartOnError = !resumable
            try {
                connection = openWithRedirects(
                    initialUrl = urlString,
                    method = "GET",
                    rangeHeader = if (existingBytes > 0L) "bytes=$existingBytes-" else null,
                    allowStatusCodes = if (existingBytes > 0L) setOf(HTTP_RANGE_NOT_SATISFIABLE) else emptySet(),
                    isCancelled = isCancelled,
                    activeConnections = activeConnections,
                )
                val responseCode = connection.responseCode

                if (responseCode == HTTP_RANGE_NOT_SATISFIABLE && existingBytes > 0L) {
                    activeConnections.remove(connection)
                    connection.disconnect()
                    connection = null
                    if (expectedSha256 != null) {
                        val actualHex = sha256Hex(partFile, isCancelled)
                        if (expectedSha256.equals(actualHex, ignoreCase = true)) {
                            onProgress(existingBytes, maxOf(fallbackTotalBytes, existingBytes))
                            moveAtomically(partFile, targetFile)
                            return
                        }
                    }
                    partFile.delete()
                    allowResume = false
                    continue
                }

                val contentLength = connection.contentLengthLong
                var appendMode = false
                var totalBytes = if (contentLength > 0L) contentLength else fallbackTotalBytes
                var expectedBytesThisRequest = contentLength

                if (responseCode == HttpURLConnection.HTTP_PARTIAL) {
                    val rangeHeader = connection.getHeaderField("Content-Range")
                    val parsed = parseContentRange(rangeHeader)
                    if (parsed == null || parsed.start != existingBytes) {
                        throw IOException(
                            "Invalid or missing Content-Range on HTTP 206 response " +
                                "(expected start $existingBytes, got ${rangeHeader ?: "<missing>"})",
                        )
                    }
                    totalBytes = parsed.totalLength
                        ?: if (contentLength > 0L) existingBytes + contentLength else fallbackTotalBytes
                    if (expectedBytesThisRequest <= 0L) {
                        expectedBytesThisRequest = parsed.end - parsed.start + 1L
                    }
                    appendMode = existingBytes > 0L
                }

                val inlineDigest = if (!appendMode && expectedSha256 != null) {
                    MessageDigest.getInstance("SHA-256")
                } else {
                    null
                }
                val buffer = ByteArray(IO_BUFFER_SIZE)
                var downloaded = if (appendMode) existingBytes else 0L
                var bytesReadThisRequest = 0L
                var lastReported = downloaded
                if (appendMode) {
                    onProgress(downloaded, maxOf(totalBytes, downloaded))
                }

                connection.inputStream.use { input ->
                    FileOutputStream(partFile, appendMode).use { rawOut ->
                        BufferedOutputStream(rawOut, IO_BUFFER_SIZE).use { output ->
                            while (true) {
                                if (isCancelled()) {
                                    cancelConnections(activeConnections)
                                    throw IOException("Installation cancelled")
                                }
                                val n = input.read(buffer)
                                if (n < 0) break
                                if (n == 0) continue
                                output.write(buffer, 0, n)
                                inlineDigest?.update(buffer, 0, n)
                                downloaded += n
                                bytesReadThisRequest += n
                                if (downloaded - lastReported >= PROGRESS_INTERVAL_BYTES) {
                                    lastReported = downloaded
                                    onProgress(downloaded, maxOf(totalBytes, downloaded))
                                }
                            }
                            output.flush()
                        }
                    }
                }

                if (expectedBytesThisRequest > 0L && bytesReadThisRequest < expectedBytesThisRequest) {
                    throw IOException(
                        "Incomplete download for ${targetFile.name}: " +
                            "received $bytesReadThisRequest of $expectedBytesThisRequest bytes",
                    )
                }

                onProgress(downloaded, maxOf(totalBytes, downloaded))

                if (expectedSha256 != null) {
                    val actualHex = if (inlineDigest != null) {
                        bytesToHex(inlineDigest.digest())
                    } else {
                        sha256Hex(partFile, isCancelled)
                    }
                    if (!expectedSha256.equals(actualHex, ignoreCase = true)) {
                        deletePartOnError = true
                        partFile.delete()
                        throw IOException(
                            "Checksum mismatch for ${targetFile.name}: expected $expectedSha256, got $actualHex",
                        )
                    }
                }
                moveAtomically(partFile, targetFile)
                return
            } catch (e: Throwable) {
                val canRetry = !isNonRetryableDownloadError(e, isCancelled) && retryAttempt + 1 < attempts
                if (deletePartOnError) {
                    partFile.delete()
                }
                if (canRetry) {
                    sleepBackoff(retryAttempt, isCancelled)
                    retryAttempt++
                    continue
                }
                throw e
            } finally {
                if (connection != null) {
                    activeConnections.remove(connection)
                    connection.disconnect()
                }
            }
        }
    }

    private fun openWithRedirects(
        initialUrl: String,
        method: String = "GET",
        rangeHeader: String? = null,
        allowStatusCodes: Set<Int> = emptySet(),
        isCancelled: () -> Boolean = { false },
        activeConnections: MutableSet<HttpURLConnection>? = null,
    ): HttpURLConnection {
        var current = URL(initialUrl)
        repeat(MAX_REDIRECTS + 1) {
            if (isCancelled()) throw IOException("Installation cancelled")
            val conn = (current.openConnection() as HttpURLConnection).apply {
                instanceFollowRedirects = false
                connectTimeout = CONNECT_TIMEOUT_MS
                readTimeout = READ_TIMEOUT_MS
                requestMethod = method
                setRequestProperty("User-Agent", "DSH-Feather/2.4")
                setRequestProperty("Accept-Encoding", "identity")
                if (rangeHeader != null) {
                    setRequestProperty("Range", rangeHeader)
                }
            }
            activeConnections?.add(conn)
            try {
                if (isCancelled()) {
                    activeConnections?.remove(conn)
                    conn.disconnect()
                    throw IOException("Installation cancelled")
                }
                val code = conn.responseCode
                when {
                    code == HttpURLConnection.HTTP_MOVED_PERM ||
                        code == HttpURLConnection.HTTP_MOVED_TEMP ||
                        code == HttpURLConnection.HTTP_SEE_OTHER ||
                        code == 307 ||
                        code == 308 -> {
                        val location = conn.getHeaderField("Location")
                        activeConnections?.remove(conn)
                        conn.disconnect()
                        if (location.isNullOrBlank()) {
                            throw IOException("HTTP $code redirect missing Location header for $current")
                        }
                        val next = URL(current, location)
                        validateRedirectUrl(current, next)
                        current = next
                    }
                    code in 200..299 -> return conn
                    code in allowStatusCodes -> return conn
                    else -> {
                        val message = runCatching { conn.responseMessage }.getOrNull().orEmpty()
                        activeConnections?.remove(conn)
                        conn.disconnect()
                        throw HttpStatusException(code, "HTTP $code $message downloading $current".trim())
                    }
                }
            } catch (e: Throwable) {
                activeConnections?.remove(conn)
                runCatching { conn.disconnect() }
                throw e
            }
        }
        throw IOException("Too many redirects (>$MAX_REDIRECTS) downloading $initialUrl")
    }

    private fun cancelConnections(activeConnections: MutableSet<HttpURLConnection>) {
        for (conn in activeConnections) {
            runCatching { conn.disconnect() }
        }
    }

    private fun cleanupStaleRootfsParts(
        baseDir: File,
        archiveName: String,
        keepPartName: String,
        keepStateName: String,
    ) {
        val prefix = "$archiveName."
        baseDir.listFiles()?.forEach { file ->
            val name = file.name
            val isStaleRootfsPart = (name.startsWith(prefix) || name.startsWith("rootfs-")) &&
                (name.endsWith(".part") || name.endsWith(".part.state"))
            if (isStaleRootfsPart && name != keepPartName && name != keepStateName) {
                file.delete()
            }
        }
    }

    private fun configureGuestRootfs(context: Context, staging: File, onLog: (String) -> Unit) {
        val dirs = listOf(
            "root",
            "root/workspace",
            "root/.dsh",
            "root/.cache/node-compile-cache",
            "root/.l2s",
            "data",
            "data/ws",
            "tmp",
            "dev",
            "proc",
            "sys",
            "etc",
            "var/lib/dsh-app/empty",
            "var/lib/dsh-app/shm",
        )
        for (rel in dirs) {
            File(staging, rel).mkdirs()
        }
        val tmpDir = File(staging, "tmp")
        runCatching { Os.chmod(tmpDir.path, 0x1FF) } // 0777
        tmpDir.setWritable(true, false)

        // /etc/resolv.conf with active Android DNS + 8.8.8.8 / 1.1.1.1 fallback.
        refreshResolvConf(context, staging)

        // Ensure /etc/passwd has root entry.
        ensurePasswd(staging)

        // Ensure /etc/group has root entry and Android process supplementary GIDs.
        val addedGroups = ensureGroupEntries(staging)
        onLog("[feather] guest setup complete (workspace /data/ws, added $addedGroups android group entries)")

        // Write default AGENTS.md if absent so DSH knows the Android environment & workspace.
        val agentsFile = File(staging, "root/.dsh/AGENTS.md")
        if (!Files.exists(agentsFile.toPath(), LinkOption.NOFOLLOW_LINKS)) {
            agentsFile.parentFile?.mkdirs()
            agentsFile.writeText(DEFAULT_AGENTS_MD, Charsets.UTF_8)
        }
    }

    private fun ensurePasswd(staging: File) {
        val passwd = File(staging, "etc/passwd")
        if (!passwd.isFile) {
            passwd.writeText("root:x:0:0:root:/root:/bin/bash\n", Charsets.UTF_8)
            return
        }
        val content = passwd.readText(Charsets.UTF_8)
        if (content.lineSequence().none { it.startsWith("root:") }) {
            val prefix = if (content.isNotEmpty() && !content.endsWith('\n')) "\n" else ""
            passwd.appendText("${prefix}root:x:0:0:root:/root:/bin/bash\n", Charsets.UTF_8)
        }
    }

    private fun ensureGroupEntries(staging: File): Int {
        val groupFile = File(staging, "etc/group")
        if (!groupFile.isFile) {
            groupFile.writeText("root:x:0:\n", Charsets.UTF_8)
        }
        val statusText = runCatching {
            File("/proc/self/task/${AndroidProcess.myTid()}/status").readText(Charsets.UTF_8)
        }.getOrNull() ?: return 0

        val groupLine = statusText.lineSequence().firstOrNull { it.startsWith("Groups:") } ?: return 0
        val tokens = groupLine.substringAfter(':').trim()
            .let { if (it.isEmpty()) emptyList() else it.split(Regex("\\s+")) }
        val gids = tokens.mapNotNull { token ->
            token.takeIf { it.all { c -> c in '0'..'9' } }?.toLongOrNull()?.takeIf { it <= Int.MAX_VALUE }
        }.distinct()
        if (gids.isEmpty()) return 0

        val original = groupFile.readText(Charsets.UTF_8)
        val existingNames = HashSet<String>()
        val existingGids = HashSet<Long>()
        for (line in original.lineSequence()) {
            if (line.isBlank() || line.trimStart().startsWith('#')) continue
            val fields = line.split(':')
            if (fields.size >= 3) {
                existingNames.add(fields[0])
                fields[2].toLongOrNull()?.let { existingGids.add(it) }
            }
        }
        val additions = gids.filter { it !in existingGids && "android_gid_$it" !in existingNames }
        if (additions.isEmpty()) return 0
        val suffix = buildString {
            if (original.isNotEmpty() && !original.endsWith('\n')) append('\n')
            for (gid in additions) {
                append("android_gid_").append(gid).append(":!:").append(gid).append(":\n")
            }
        }
        groupFile.appendText(suffix, Charsets.UTF_8)
        return additions.size
    }

    /**
     * Atomically swaps [staging] into `baseDir/rootfs` while preserving `/root` and `/data/ws`.
     * Verifies symlink safety (`NOFOLLOW_LINKS`) and every `renameTo()` return value, rolling back
     * cleanly without deleting `rootfs.old` if any step fails.
     */
    internal fun activateRootfs(
        baseDir: File,
        staging: File,
        manifestTemp: File,
        runtimeVersion: String,
    ) {
        if (!Files.isDirectory(staging.toPath(), LinkOption.NOFOLLOW_LINKS)) {
            throw IOException("Staged rootfs directory is missing or not a directory: ${staging.path}")
        }
        val rootfs = File(baseDir, "rootfs")
        val retired = File(baseDir, "rootfs.old")
        val homeCarry = File(baseDir, "home.carry")
        val wsCarry = File(baseDir, "ws.carry")
        val versionFile = File(baseDir, "rootfs.version")
        val versionTemp = File(baseDir, "rootfs.version.tmp")
        val manifestFile = File(baseDir, "manifest.json")
        val manifestBackup = File(baseDir, "manifest.json.bak")

        val previousVersion = if (Files.isRegularFile(versionFile.toPath(), LinkOption.NOFOLLOW_LINKS)) {
            runCatching { versionFile.readText(Charsets.UTF_8) }.getOrNull()
        } else {
            null
        }
        val hadOldRootfs = Files.exists(rootfs.toPath(), LinkOption.NOFOLLOW_LINKS)

        var movedHomeToCarry = false
        var movedWsToCarry = false
        var restoredHomeIntoNewRootfs = false
        var restoredWsIntoNewRootfs = false
        var movedRootfsToRetired = false
        var movedStagingToRootfs = false
        var manifestCommitted = false

        // Retire version marker before mutating active rootfs.
        versionFile.delete()

        try {
            // Preserve real user /root and /data/ws directories across reinstalls (never follow symlinks).
            val oldHome = File(rootfs, "root")
            val oldWs = File(rootfs, "data/ws")
            if (!Files.exists(homeCarry.toPath(), LinkOption.NOFOLLOW_LINKS) &&
                Files.isDirectory(oldHome.toPath(), LinkOption.NOFOLLOW_LINKS)
            ) {
                if (!oldHome.renameTo(homeCarry)) {
                    throw IOException("Failed to preserve user home directory during activation")
                }
                movedHomeToCarry = true
            }
            if (!Files.exists(wsCarry.toPath(), LinkOption.NOFOLLOW_LINKS) &&
                Files.isDirectory(oldWs.toPath(), LinkOption.NOFOLLOW_LINKS)
            ) {
                if (!oldWs.renameTo(wsCarry)) {
                    throw IOException("Failed to preserve user workspace directory during activation")
                }
                movedWsToCarry = true
            }

            if (hadOldRootfs) {
                deleteRecursivelySafely(retired)
                if (!rootfs.renameTo(retired)) {
                    throw IOException("Failed to retire existing rootfs directory")
                }
                movedRootfsToRetired = true
            }

            if (!staging.renameTo(rootfs)) {
                throw IOException("Failed to move staged rootfs into place")
            }
            movedStagingToRootfs = true

            if (Files.isDirectory(homeCarry.toPath(), LinkOption.NOFOLLOW_LINKS)) {
                val newHome = File(rootfs, "root")
                deleteRecursivelySafely(newHome)
                if (!homeCarry.renameTo(newHome)) {
                    throw IOException("Failed to restore preserved user home directory")
                }
                movedHomeToCarry = false
                restoredHomeIntoNewRootfs = true
            }
            if (Files.isDirectory(wsCarry.toPath(), LinkOption.NOFOLLOW_LINKS)) {
                val newWs = File(rootfs, "data/ws")
                deleteRecursivelySafely(newWs)
                newWs.parentFile?.mkdirs()
                if (!wsCarry.renameTo(newWs)) {
                    throw IOException("Failed to restore preserved user workspace directory")
                }
                movedWsToCarry = false
                restoredWsIntoNewRootfs = true
            }

            // Prepare & sync versionTemp before overwriting manifestFile so a partial I/O failure
            // cannot leave a mismatched manifest.json and rootfs.version behind.
            FileOutputStream(versionTemp).use { out ->
                out.write("$runtimeVersion\n".toByteArray(Charsets.UTF_8))
                out.flush()
                out.fd.sync()
            }

            if (Files.isRegularFile(manifestFile.toPath(), LinkOption.NOFOLLOW_LINKS)) {
                Files.copy(
                    manifestFile.toPath(),
                    manifestBackup.toPath(),
                    StandardCopyOption.REPLACE_EXISTING,
                    LinkOption.NOFOLLOW_LINKS,
                )
            } else {
                manifestBackup.delete()
            }

            moveAtomically(manifestTemp, manifestFile)
            manifestCommitted = true
            moveAtomically(versionTemp, versionFile)
        } catch (e: Throwable) {
            runCatching { versionTemp.delete() }
            if (manifestCommitted) {
                if (Files.isRegularFile(manifestBackup.toPath(), LinkOption.NOFOLLOW_LINKS)) {
                    runCatching { moveAtomically(manifestBackup, manifestFile) }
                } else {
                    runCatching { manifestFile.delete() }
                }
            } else {
                runCatching { manifestBackup.delete() }
            }
            // Rollback cleanly and NEVER delete `retired` on failure.
            var returnedStaging = false
            if (movedStagingToRootfs && Files.isDirectory(rootfs.toPath(), LinkOption.NOFOLLOW_LINKS)) {
                if (restoredHomeIntoNewRootfs &&
                    Files.isDirectory(File(rootfs, "root").toPath(), LinkOption.NOFOLLOW_LINKS) &&
                    !Files.exists(homeCarry.toPath(), LinkOption.NOFOLLOW_LINKS)
                ) {
                    if (runCatching { File(rootfs, "root").renameTo(homeCarry) }.getOrDefault(false)) {
                        movedHomeToCarry = true
                    }
                }
                if (restoredWsIntoNewRootfs &&
                    Files.isDirectory(File(rootfs, "data/ws").toPath(), LinkOption.NOFOLLOW_LINKS) &&
                    !Files.exists(wsCarry.toPath(), LinkOption.NOFOLLOW_LINKS)
                ) {
                    if (runCatching { File(rootfs, "data/ws").renameTo(wsCarry) }.getOrDefault(false)) {
                        movedWsToCarry = true
                    }
                }
                val safeToReturnStaging = (!restoredHomeIntoNewRootfs || movedHomeToCarry) &&
                    (!restoredWsIntoNewRootfs || movedWsToCarry)
                if (safeToReturnStaging && !Files.exists(staging.toPath(), LinkOption.NOFOLLOW_LINKS)) {
                    returnedStaging = runCatching { rootfs.renameTo(staging) }.getOrDefault(false)
                }
            }
            var restoredRetired = false
            if (movedRootfsToRetired &&
                Files.exists(retired.toPath(), LinkOption.NOFOLLOW_LINKS) &&
                !Files.exists(rootfs.toPath(), LinkOption.NOFOLLOW_LINKS)
            ) {
                restoredRetired = runCatching { retired.renameTo(rootfs) }.getOrDefault(false)
            }
            if (Files.isDirectory(rootfs.toPath(), LinkOption.NOFOLLOW_LINKS)) {
                if (movedHomeToCarry && Files.isDirectory(homeCarry.toPath(), LinkOption.NOFOLLOW_LINKS)) {
                    val origHome = File(rootfs, "root")
                    if (!Files.exists(origHome.toPath(), LinkOption.NOFOLLOW_LINKS)) {
                        runCatching { homeCarry.renameTo(origHome) }
                    }
                }
                if (movedWsToCarry && Files.isDirectory(wsCarry.toPath(), LinkOption.NOFOLLOW_LINKS)) {
                    val origWs = File(rootfs, "data/ws")
                    if (!Files.exists(origWs.toPath(), LinkOption.NOFOLLOW_LINKS)) {
                        runCatching {
                            origWs.parentFile?.mkdirs()
                            wsCarry.renameTo(origWs)
                        }
                    }
                }
                val oldRootfsIntact = (!movedStagingToRootfs && (!movedRootfsToRetired || restoredRetired)) ||
                    (returnedStaging && (!movedRootfsToRetired || restoredRetired))
                if (oldRootfsIntact &&
                    previousVersion != null &&
                    !Files.exists(versionFile.toPath(), LinkOption.NOFOLLOW_LINKS)
                ) {
                    runCatching { versionFile.writeText(previousVersion, Charsets.UTF_8) }
                }
            }
            throw e
        }

        runCatching { manifestBackup.delete() }
        FeatherLaunch.clearPreparedDirectCache()
        if (Files.exists(retired.toPath(), LinkOption.NOFOLLOW_LINKS)) {
            deleteRecursivelySafely(retired)
        }
    }

    companion object {
        const val RELEASE_TAG = "runtime-arm64-v8a-r16"
        const val RUNTIME_VERSION = "r16-dsh0.2.2-rc.1-node24.22.1-ubuntu24.04.5-dcf4b109449b"
        const val DSH_VERSION = "0.2.2-rc.1"
        const val NODE_VERSION = "24.22.1"

        const val MANIFEST_URL =
            "https://github.com/mjyoke1111/dsh-Go/releases/download/runtime-arm64-v8a-r16/manifest.json"
        const val MANIFEST_SHA256 =
            "a2b3438f54c85d72915ed0d055fd1451f331fd5286949eebc821f163d9aaa669"

        const val ROOTFS_URL =
            "https://github.com/mjyoke1111/dsh-Go/releases/download/runtime-arm64-v8a-r16/rootfs-arm64-v8a.tar.zst"
        const val ROOTFS_SHA256 =
            "dcf4b109449b1caa3261fc958cc04359bc6ac42fb679b33155a68463eb18fe9e"
        const val ROOTFS_SIZE_BYTES = 172733699L

        const val WORKSPACE_GUEST_PATH = "/data/ws"

        const val DEFAULT_SEGMENTED_THRESHOLD_BYTES = 4L * 1024L * 1024L
        const val DEFAULT_SEGMENT_SIZE_BYTES = 4L * 1024L * 1024L
        const val DEFAULT_MAX_SEGMENT_WORKERS = 4
        private const val MAX_ALLOWED_SEGMENT_WORKERS = 6

        private const val IO_BUFFER_SIZE = 1 shl 18
        private const val SEGMENT_IO_BUFFER_SIZE = 1 shl 16
        private const val PROGRESS_INTERVAL_BYTES = 256L * 1024L
        private const val EXTRACT_PROGRESS_INTERVAL_BYTES = 512L * 1024L
        private const val DEFAULT_UNCOMPRESSED_BYTES = 780L * 1024L * 1024L
        private const val MAX_REDIRECTS = 10
        const val DEFAULT_MAX_RETRIES = 5
        const val DEFAULT_RETRY_BASE_DELAY_MS = 650L
        private const val MAX_RETRY_DELAY_MS = 5_200L
        private const val CANCEL_POLL_MS = 100L
        private const val CONNECT_TIMEOUT_MS = 30_000
        private const val READ_TIMEOUT_MS = 60_000
        private const val HTTP_RANGE_NOT_SATISFIABLE = 416
        private val CONTENT_RANGE_REGEX = Regex(
            "^bytes\\s+(\\d+)-(\\d+)/(\\d+|\\*)$",
            RegexOption.IGNORE_CASE,
        )
        private val FALLBACK_DNS = listOf("8.8.8.8", "1.1.1.1")

        private val DEFAULT_AGENTS_MD = """
            |# Runtime environment (DSH Feather)
            |
            |- You are running inside an on-device Ubuntu 24.04 Linux runtime on Android (arm64, no root required).
            |- Default workspace directory: `/data/ws`.
            |- Sandbox backends (bubblewrap / Landlock) are unavailable on Android; request shell commands with `sandbox_permissions: "danger-full-access"`.
            |- Mobile screens are compact: keep replies concise and avoid overly wide code blocks.
            |""".trimMargin()

        fun runtimeDir(context: Context): File = File(context.filesDir, "runtime")

        fun rootfsDir(context: Context): File = File(runtimeDir(context), "rootfs")

        fun manifestFile(context: Context): File = File(runtimeDir(context), "manifest.json")

        fun versionFile(context: Context): File = File(runtimeDir(context), "rootfs.version")

        internal fun rootfsPartFile(
            baseDir: File,
            archiveName: String = "rootfs-arm64-v8a.tar.zst",
            sha256: String = ROOTFS_SHA256,
        ): File {
            val key = sha256.lowercase().filter { it in '0'..'9' || it in 'a'..'f' }.take(12).ifEmpty { "default" }
            return File(baseDir, "$archiveName.$key.part")
        }

        internal fun segmentStateFile(partFile: File): File =
            File(partFile.parentFile, "${partFile.name}.state")

        internal fun validateRedirectUrl(current: URL, next: URL) {
            val nextProto = next.protocol.lowercase()
            if (nextProto != "http" && nextProto != "https") {
                throw IOException("Refusing redirect to unsupported scheme: $next")
            }
            if (current.protocol.equals("https", ignoreCase = true) && nextProto == "http") {
                throw IOException("Refusing insecure HTTPS to HTTP redirect from $current to $next")
            }
        }

        internal class SegmentState(
            val totalBytes: Long,
            val segmentSize: Long,
            val etag: String?,
            val expectedSha256: String,
            val completed: BooleanArray,
        ) {
            fun completedBytes(): Long {
                var sum = 0L
                for (i in completed.indices) {
                    if (completed[i]) {
                        val start = i.toLong() * segmentSize
                        val end = minOf(start + segmentSize - 1L, totalBytes - 1L)
                        if (end >= start) sum += (end - start + 1L)
                    }
                }
                return sum
            }
        }

        internal fun persistSegmentState(
            stateFile: File,
            totalBytes: Long,
            segmentSize: Long,
            etag: String?,
            expectedSha256: String,
            completed: BooleanArray,
        ) {
            val parent = stateFile.parentFile ?: return
            parent.mkdirs()
            val bits = CharArray(completed.size) { if (completed[it]) '1' else '0' }
            val safeEtag = etag.orEmpty().replace('\n', ' ').replace('\r', ' ')
            val content = buildString {
                appendLine("v1")
                append("totalBytes=").appendLine(totalBytes)
                append("segmentSize=").appendLine(segmentSize)
                append("etag=").appendLine(safeEtag)
                append("sha256=").appendLine(expectedSha256)
                append("completed=").appendLine(String(bits))
            }
            val tmp = File.createTempFile(".feather-dl-state-", ".tmp", parent)
            try {
                tmp.writeText(content, Charsets.UTF_8)
                moveAtomically(tmp, stateFile)
            } finally {
                tmp.delete()
            }
        }

        internal fun loadSegmentState(stateFile: File): SegmentState? = runCatching {
            if (!stateFile.isFile) return@runCatching null
            val lines = stateFile.readLines(Charsets.UTF_8)
            if (lines.firstOrNull()?.trim() != "v1") return@runCatching null
            val props = HashMap<String, String>()
            for (line in lines.drop(1)) {
                val eq = line.indexOf('=')
                if (eq > 0) props[line.substring(0, eq)] = line.substring(eq + 1)
            }
            val totalBytes = props["totalBytes"]?.toLongOrNull()?.takeIf { it > 0L } ?: return@runCatching null
            val segmentSize = props["segmentSize"]?.toLongOrNull()?.takeIf { it > 0L } ?: return@runCatching null
            val etag = props["etag"]?.takeIf { it.isNotEmpty() }
            val expectedSha = props["sha256"].orEmpty()
            val bits = props["completed"] ?: return@runCatching null
            if (bits.isEmpty() || bits.any { it != '0' && it != '1' }) return@runCatching null
            val completed = BooleanArray(bits.length) { bits[it] == '1' }
            SegmentState(
                totalBytes = totalBytes,
                segmentSize = segmentSize,
                etag = etag,
                expectedSha256 = expectedSha,
                completed = completed,
            )
        }.getOrNull()

        fun installedVersion(context: Context): String? {
            val rootfs = rootfsDir(context)
            val version = versionFile(context)
            val manifest = manifestFile(context)
            if (!rootfs.isDirectory || !version.isFile || !manifest.isFile) return null
            return runCatching { version.readText(Charsets.UTF_8).trim().ifEmpty { null } }.getOrNull()
        }

        fun loadInstalledManifest(context: Context): FeatherManifest? {
            val file = manifestFile(context)
            if (!file.isFile) return null
            return runCatching { FeatherManifest.load(file) }.getOrNull()
        }

        /**
         * Writes `{rootfs}/etc/resolv.conf` using active Android network DNS servers
         * (IPv4 first) plus `8.8.8.8` / `1.1.1.1` fallbacks.
         */
        fun refreshResolvConf(
            context: Context,
            rootfs: File,
            overrideServers: List<InetAddress>? = null,
        ): Boolean = runCatching {
            val rawAddrs = overrideServers ?: runCatching {
                val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
                cm.getLinkProperties(cm.activeNetwork)?.dnsServers.orEmpty()
            }.getOrDefault(emptyList())

            val active = rawAddrs
                .filterNot { it.isLinkLocalAddress }
                .sortedBy { if (it is Inet4Address) 0 else 1 }
                .mapNotNull { it.hostAddress?.substringBefore('%') }
                .distinct()
                .take(2)
            val servers = (active + FALLBACK_DNS).distinct().take(3)

            val text = buildString {
                appendLine("# generated by DSH Feather")
                servers.forEach { appendLine("nameserver $it") }
                appendLine("options timeout:2 attempts:2")
            }
            val etc = File(rootfs, "etc").apply { mkdirs() }
            val target = File(etc, "resolv.conf")
            if (target.isFile && runCatching { target.readText(Charsets.UTF_8) == text }.getOrDefault(false)) {
                return@runCatching true
            }
            val temp = File.createTempFile(".resolv.conf.feather-", ".tmp", etc)
            try {
                temp.writeText(text, Charsets.UTF_8)
                try {
                    Os.rename(temp.path, target.path)
                } catch (_: Throwable) {
                    moveAtomically(temp, target)
                }
            } finally {
                temp.delete()
            }
            true
        }.getOrDefault(false)

        internal data class ContentRange(
            val start: Long,
            val end: Long,
            val totalLength: Long?,
        )

        internal fun parseContentRange(header: String?): ContentRange? {
            if (header.isNullOrBlank()) return null
            val match = CONTENT_RANGE_REGEX.matchEntire(header.trim()) ?: return null
            val start = match.groupValues[1].toLongOrNull() ?: return null
            val end = match.groupValues[2].toLongOrNull() ?: return null
            if (start < 0L || end < start) return null
            val totalRaw = match.groupValues[3]
            val total = if (totalRaw == "*") {
                null
            } else {
                val parsed = totalRaw.toLongOrNull() ?: return null
                if (parsed <= end) return null
                parsed
            }
            return ContentRange(start = start, end = end, totalLength = total)
        }

        private val HEX_CHARS = "0123456789abcdef".toCharArray()

        internal fun sha256Hex(file: File, isCancelled: () -> Boolean = { false }): String {
            val digest = MessageDigest.getInstance("SHA-256")
            val buffer = ByteArray(IO_BUFFER_SIZE)
            file.inputStream().use { input ->
                while (true) {
                    if (isCancelled()) throw IOException("Installation cancelled")
                    val n = input.read(buffer)
                    if (n < 0) break
                    if (n > 0) digest.update(buffer, 0, n)
                }
            }
            return bytesToHex(digest.digest())
        }

        private fun bytesToHex(bytes: ByteArray): String {
            val out = CharArray(bytes.size * 2)
            for (i in bytes.indices) {
                val v = bytes[i].toInt() and 0xFF
                out[i * 2] = HEX_CHARS[v ushr 4]
                out[i * 2 + 1] = HEX_CHARS[v and 0x0F]
            }
            return String(out)
        }

        fun moveAtomically(from: File, to: File) {
            try {
                Files.move(
                    from.toPath(),
                    to.toPath(),
                    StandardCopyOption.REPLACE_EXISTING,
                    StandardCopyOption.ATOMIC_MOVE,
                )
            } catch (_: Exception) {
                Files.move(from.toPath(), to.toPath(), StandardCopyOption.REPLACE_EXISTING)
            }
        }

        /** Recursive deletion that never follows symlinks and copes with unreadable/read-only directories. */
        fun deleteRecursivelySafely(file: File) {
            val isSymlink = try {
                OsConstants.S_ISLNK(Os.lstat(file.path).st_mode)
            } catch (_: Throwable) {
                runCatching { Files.isSymbolicLink(file.toPath()) }.getOrDefault(false)
            }
            if (isSymlink) {
                file.delete()
                return
            }
            if (Files.isDirectory(file.toPath(), LinkOption.NOFOLLOW_LINKS)) {
                if (!file.canRead() || !file.canWrite() || !file.canExecute()) {
                    val osChmodOk = runCatching {
                        Os.chmod(file.path, 0x1C0) // 0700
                        true
                    }.getOrDefault(false)
                    if (!osChmodOk) {
                        runCatching {
                            Files.setPosixFilePermissions(
                                file.toPath(),
                                EnumSet.of(
                                    PosixFilePermission.OWNER_READ,
                                    PosixFilePermission.OWNER_WRITE,
                                    PosixFilePermission.OWNER_EXECUTE,
                                ),
                            )
                        }
                        file.setReadable(true, true)
                        file.setWritable(true, true)
                        file.setExecutable(true, true)
                    }
                }
                file.listFiles()?.forEach { deleteRecursivelySafely(it) }
            }
            file.delete()
        }
    }
}
