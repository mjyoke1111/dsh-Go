package io.github.mjyoke1111.dsh_feather.runtime

import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import java.io.BufferedInputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.FilterInputStream
import java.io.IOException
import java.io.InputStream
import java.nio.ByteBuffer
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.Paths
import java.nio.file.attribute.PosixFilePermission
import java.util.EnumSet
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.Future
import java.util.concurrent.Semaphore
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import java.util.zip.GZIPInputStream
import org.tukaani.xz.XZInputStream

/**
 * Streaming tar extractor for the rootfs bundle (.tar.xz / .tar.gz / .tar).
 *
 * Handles ustar, GNU long names ('L'/'K'), and pax headers ('x'); restores file modes
 * and symlinks; converts validated hardlinks into file copies; writes small regular
 * files concurrently through a bounded 4-thread / 12 MiB writer pool; writes aligned
 * 4 KiB runs of zeros in large files as sparse holes; skips device nodes and FIFOs.
 */
class TarExtractor(
    private val root: File,
    private val onProgress: (compressedRead: Long) -> Unit = {},
) {
    private class CountingStream(
        input: InputStream,
        private val onRead: (Long) -> Unit,
    ) : FilterInputStream(input) {
        var count = 0L
            private set

        override fun read(): Int {
            val b = super.read()
            if (b >= 0) advance(1)
            return b
        }

        override fun read(b: ByteArray, off: Int, len: Int): Int {
            val n = super.read(b, off, len)
            if (n > 0) advance(n.toLong())
            return n
        }

        private fun advance(n: Long) {
            count += n
            onRead(count)
        }
    }

    private val rootCanonical: String = root.canonicalPath
    private val freshRoot: Boolean = root.list()?.isEmpty() != false
    private val verifiedParents = HashSet<String>()
    private val createdDirs = HashSet<String>()
    private val writtenPaths = HashSet<String>()
    private val deferredDirModes = ArrayList<Pair<File, Int>>()
    private val copyBuffer = ByteArray(IO_BUFFER_SIZE)

    // Bounded producer-consumer small-file writer pool (4 I/O threads, 12 MiB budget).
    private var writerPool: ExecutorService? = null
    private val writerThreadIds = AtomicInteger(0)
    private val writerBudget = Semaphore(WRITER_BUDGET_UNITS)
    private val writerFailure = AtomicReference<Throwable?>(null)
    private val inFlightPaths = ConcurrentHashMap.newKeySet<String>()
    private val pendingWrites = ArrayList<Future<*>>()
    private val bufferBuckets = Array(BUCKET_SIZES.size) { ConcurrentLinkedQueue<ByteArray>() }

    fun extract(raw: InputStream, fileName: String) {
        val counting = CountingStream(raw.buffered(IO_BUFFER_SIZE), onProgress)
        val decoded: InputStream = when {
            fileName.endsWith(".gz") || fileName.endsWith(".tgz") -> GZIPInputStream(counting, IO_BUFFER_SIZE)
            fileName.endsWith(".xz") -> XZInputStream(counting)
            else -> counting
        }
        extractDecoded(decoded)
    }

    fun extractDecoded(decoded: InputStream) {
        val stream = if (decoded is ParallelXZInputStream || decoded is BufferedInputStream) {
            decoded
        } else {
            decoded.buffered(IO_BUFFER_SIZE)
        }
        try {
            stream.use {
                readArchive(it)
                // Consume trailing tar padding so the full underlying stream finishes cleanly.
                while (it.read(copyBuffer) >= 0) {}
            }
            flushWriterPool()
        } finally {
            shutdownWriterPool()
        }
        // Restore directory modes last so read-only directories can still be populated.
        // Never chmod symlinks in case a later archive entry replaced a directory with a link.
        for ((dir, mode) in deferredDirModes.asReversed()) {
            if (!isSymlink(dir) && Files.isDirectory(dir.toPath(), LinkOption.NOFOLLOW_LINKS)) {
                chmod(dir, mode)
            }
        }
    }

    private fun readArchive(input: InputStream) {
        val header = ByteArray(BLOCK)
        var longName: String? = null
        var longLink: String? = null
        var paxPath: String? = null
        var paxLink: String? = null
        var paxSize: Long? = null
        var zeroBlocks = 0
        while (true) {
            checkWriterFailure()
            if (!readFully(input, header)) break
            if (header.all { it.toInt() == 0 }) {
                if (++zeroBlocks >= 2) break
                continue
            }
            zeroBlocks = 0
            val type = header[156].toInt().toChar()
            val hdrSize = parseNumber(header, 124, 12)
            if (hdrSize < 0L) throw IOException("Negative tar entry size: $hdrSize")
            if (!verifyChecksum(header)) throw IOException("Invalid tar header checksum")
            if (hdrSize > Long.MAX_VALUE - BLOCK) throw IOException("Overflowing tar entry size: $hdrSize")

            // Extended headers MUST use their own header size, never a pending PAX size.
            when (type) {
                'L' -> {
                    longName = readString(input, hdrSize)
                    continue
                }
                'K' -> {
                    longLink = readString(input, hdrSize)
                    continue
                }
                'x' -> {
                    val pax = parsePax(readExtBytes(input, hdrSize))
                    pax["path"]?.let { paxPath = it }
                    pax["linkpath"]?.let { paxLink = it }
                    if ("size" in pax) {
                        paxSize = parsePaxSize(pax.getValue("size"))
                    }
                    continue
                }
                'g' -> {
                    skip(input, padded(hdrSize))
                    continue
                }
            }
            var size = paxSize ?: hdrSize
            if (size < 0L || size > Long.MAX_VALUE - BLOCK) {
                throw IOException("Invalid tar entry size: $size")
            }
            val name = paxPath ?: longName ?: headerName(header)
            val link = paxLink ?: longLink ?: cString(header, 157, 100)
            longName = null
            longLink = null
            paxPath = null
            paxLink = null
            paxSize = null
            val modeVal = runCatching { parseNumber(header, 100, 8) }.getOrDefault(0L)
            val mode = if (modeVal < 0L) 0 else (modeVal.toInt() and 0xFFF)
            val target = resolve(name)
            if (target == null) {
                skip(input, padded(size))
                continue
            }
            when (type) {
                '5' -> {
                    val targetPath = target.toPath()
                    if (!freshRoot || target.path in writtenPaths || target.path in inFlightPaths) {
                        flushWriterPool()
                        if (Files.exists(targetPath, LinkOption.NOFOLLOW_LINKS) &&
                            !Files.isDirectory(targetPath, LinkOption.NOFOLLOW_LINKS)
                        ) {
                            if (!target.delete() && Files.exists(targetPath, LinkOption.NOFOLLOW_LINKS)) {
                                throw IOException("Failed to remove non-directory before mkdir: ${target.path}")
                            }
                            evictPathPrefix(target.path)
                        }
                    }
                    ensureDir(target)
                    deferredDirModes += target to (if (mode == 0) 0x1ED else mode) // 0755
                }
                '2' -> {
                    flushWriterPool()
                    if (link.indexOf('\u0000') < 0) {
                        target.parentFile?.let(::ensureDir)
                        deleteIfExists(target)
                        createSymlink(link, target)
                        evictPathPrefix(target.path)
                        if (freshRoot) writtenPaths.add(target.path)
                    }
                }
                '1' -> {
                    flushWriterPool()
                    if (link.indexOf('\u0000') < 0) {
                        val source = resolve(link)
                        if (source != null) {
                            val sourcePath = source.toPath()
                            if (!Files.isSymbolicLink(sourcePath) &&
                                Files.isRegularFile(sourcePath, LinkOption.NOFOLLOW_LINKS)
                            ) {
                                val realSource = source.canonicalFile
                                if (realSource.path.startsWith("$rootCanonical/")) {
                                    target.parentFile?.let(::ensureDir)
                                    if (realSource.path != target.path) {
                                        val srcMode = readPosixMode(realSource)
                                        val effectiveMode = when {
                                            mode != 0 -> mode
                                            srcMode != 0 -> srcMode
                                            else -> 0x1A4
                                        }
                                        deleteIfExists(target)
                                        FileInputStream(realSource).use { src ->
                                            FileOutputStream(target).use { src.copyTo(it, IO_BUFFER_SIZE) }
                                        }
                                        if (freshRoot) writtenPaths.add(target.path)
                                        chmod(target, effectiveMode)
                                    }
                                }
                            }
                        }
                    }
                }
                '0', '\u0000', '7' -> {
                    val effectiveMode = if (mode == 0) 0x1A4 else mode // 0644
                    target.parentFile?.let(::ensureDir)
                    if (size <= SMALL_FILE_THRESHOLD) {
                        if (target.path in inFlightPaths) flushWriterPool()
                        deleteIfExists(target)
                        submitSmallFile(input, target, size.toInt(), effectiveMode)
                        skip(input, padded(size) - size)
                    } else {
                        if (target.path in inFlightPaths) flushWriterPool()
                        deleteIfExists(target)
                        FileOutputStream(target).use { out -> copyExactly(input, out, size) }
                        skip(input, padded(size) - size)
                        chmod(target, effectiveMode)
                    }
                    size = 0
                    continue
                }
                else -> Unit // '3' char dev, '4' block dev, '6' FIFO: skipped
            }
            skip(input, padded(size))
        }
    }

    private fun getOrCreateWriterPool(): ExecutorService {
        val existing = writerPool
        if (existing != null) return existing
        val created = Executors.newFixedThreadPool(WRITER_THREADS) { runnable ->
            Thread(runnable, "feather-tar-io-${writerThreadIds.getAndIncrement()}").apply { isDaemon = true }
        }
        writerPool = created
        return created
    }

    private fun submitSmallFile(input: InputStream, target: File, size: Int, mode: Int) {
        val units = ((size + BUDGET_UNIT_BYTES - 1) / BUDGET_UNIT_BYTES).coerceAtLeast(1)
        try {
            writerBudget.acquire(units)
        } catch (ie: InterruptedException) {
            Thread.currentThread().interrupt()
            throw IOException("Tar extraction interrupted", ie)
        }
        checkWriterFailure()

        val buf = acquirePooledBuffer(size)
        try {
            if (size > 0 && !readFully(input, buf, size)) {
                throw IOException("truncated tar entry")
            }
        } catch (e: Throwable) {
            releasePooledBuffer(buf)
            writerBudget.release(units)
            throw e
        }

        val targetPath = target.path
        inFlightPaths.add(targetPath)
        try {
            val future = getOrCreateWriterPool().submit {
                try {
                    writeSmallFile(target, buf, size, mode)
                } catch (t: Throwable) {
                    writerFailure.compareAndSet(null, t)
                } finally {
                    inFlightPaths.remove(targetPath)
                    releasePooledBuffer(buf)
                    writerBudget.release(units)
                }
            }
            pendingWrites.add(future)
            if (pendingWrites.size >= PRUNE_FUTURES_THRESHOLD) {
                pendingWrites.removeIf { it.isDone }
            }
        } catch (e: Throwable) {
            inFlightPaths.remove(targetPath)
            releasePooledBuffer(buf)
            writerBudget.release(units)
            throw e
        }
    }

    private fun writeSmallFile(target: File, data: ByteArray, len: Int, mode: Int) {
        if (osWriteAvailable) {
            try {
                val fd = Os.open(
                    target.path,
                    OsConstants.O_WRONLY or OsConstants.O_CREAT or OsConstants.O_TRUNC or OsConstants.O_NOFOLLOW,
                    mode and 0x1FF,
                )
                try {
                    var off = 0
                    while (off < len) {
                        val written = try {
                            Os.write(fd, data, off, len - off)
                        } catch (e: ErrnoException) {
                            if (e.errno == OsConstants.EINTR) continue
                            throw e
                        }
                        if (written <= 0) throw IOException("Short write to ${target.path}")
                        off += written
                    }
                    try {
                        Os.fchmod(fd, mode)
                    } catch (e: ErrnoException) {
                        if ((mode and 0xE00) != 0 &&
                            (e.errno == OsConstants.EPERM || e.errno == OsConstants.EINVAL || e.errno == OsConstants.ENOTSUP)
                        ) {
                            runCatching { Os.fchmod(fd, mode and 0x1FF) }
                        }
                    } catch (_: Throwable) {
                    }
                } finally {
                    runCatching { Os.close(fd) }
                }
                return
            } catch (e: RuntimeException) {
                if (e.message?.contains("not mocked") == true) {
                    osWriteAvailable = false
                } else {
                    throw e
                }
            } catch (_: LinkageError) {
                osWriteAvailable = false
            }
        }
        FileOutputStream(target).use { out ->
            if (len > 0) out.write(data, 0, len)
        }
        chmod(target, mode)
    }

    private fun flushWriterPool() {
        if (pendingWrites.isEmpty()) {
            checkWriterFailure()
            return
        }
        var interrupted = false
        for (future in pendingWrites) {
            try {
                future.get()
            } catch (_: InterruptedException) {
                interrupted = true
            } catch (t: Throwable) {
                writerFailure.compareAndSet(null, t.cause ?: t)
            }
        }
        pendingWrites.clear()
        inFlightPaths.clear()
        if (interrupted) {
            Thread.currentThread().interrupt()
            throw IOException("Tar extraction interrupted while flushing writes")
        }
        checkWriterFailure()
    }

    private fun shutdownWriterPool() {
        val pool = writerPool ?: return
        writerPool = null
        pendingWrites.clear()
        inFlightPaths.clear()
        pool.shutdownNow()
        var interrupted = false
        try {
            pool.awaitTermination(1, TimeUnit.MINUTES)
        } catch (_: InterruptedException) {
            interrupted = true
        }
        if (interrupted) Thread.currentThread().interrupt()
        bufferBuckets.forEach { it.clear() }
    }

    private fun checkWriterFailure() {
        val err = writerFailure.get() ?: return
        if (err is IOException) throw err
        throw IOException("Tar extraction write failed: ${err.message ?: err.javaClass.simpleName}", err)
    }

    private fun acquirePooledBuffer(size: Int): ByteArray {
        val bucketIdx = bucketIndexFor(size)
        return bufferBuckets[bucketIdx].poll() ?: ByteArray(BUCKET_SIZES[bucketIdx])
    }

    private fun releasePooledBuffer(buf: ByteArray) {
        val bucketIdx = BUCKET_SIZES.indexOf(buf.size)
        if (bucketIdx >= 0 && bufferBuckets[bucketIdx].size < MAX_POOLED_PER_BUCKET) {
            bufferBuckets[bucketIdx].offer(buf)
        }
    }

    private fun bucketIndexFor(size: Int): Int {
        for (i in BUCKET_SIZES.indices) {
            if (size <= BUCKET_SIZES[i]) return i
        }
        return BUCKET_SIZES.lastIndex
    }

    /** Maps an archive path into [root]; rejects absolute paths, NUL bytes, and any path escaping [root]. */
    private fun resolve(name: String): File? {
        if (name.isEmpty() || name[0] == '/' || name.indexOf('\u0000') >= 0) return null
        val segments = ArrayList<String>()
        for (part in name.split('/')) {
            when {
                part.isEmpty() || part == "." -> continue
                part == ".." -> return null
                else -> segments.add(part)
            }
        }
        if (segments.isEmpty()) return null
        val leafName = segments[segments.lastIndex]
        if (segments.size == 1) {
            return File(rootCanonical, leafName)
        }
        val expectedCanonical = buildString {
            append(rootCanonical)
            for (i in 0 until segments.lastIndex) {
                append('/').append(segments[i])
            }
        }
        val parentCanonical = if (expectedCanonical in verifiedParents) {
            expectedCanonical
        } else {
            val resolved = File(expectedCanonical).canonicalPath
            if (resolved != rootCanonical && !resolved.startsWith("$rootCanonical/")) return null
            // Only cache symlink-free parent chains so prefix eviction on symlink creation stays airtight.
            if (resolved == expectedCanonical) {
                verifiedParents.add(expectedCanonical)
            }
            resolved
        }
        return File(parentCanonical, leafName)
    }

    private fun evictPathPrefix(path: String) {
        val prefix = "$path/"
        verifiedParents.removeIf { it == path || it.startsWith(prefix) }
        createdDirs.removeIf { it == path || it.startsWith(prefix) }
    }

    private fun ensureDir(dir: File) {
        val path = dir.path
        if (path in createdDirs) return
        if (inFlightPaths.isNotEmpty() && inFlightPaths.any { it == path || path.startsWith("$it/") }) {
            flushWriterPool()
        }
        val nioPath = dir.toPath()
        if (!Files.isDirectory(nioPath, LinkOption.NOFOLLOW_LINKS)) {
            if (Files.exists(nioPath, LinkOption.NOFOLLOW_LINKS)) {
                throw IOException("Cannot create directory over existing non-directory: $path")
            }
            if (!dir.mkdirs() && !Files.isDirectory(nioPath, LinkOption.NOFOLLOW_LINKS)) {
                throw IOException("Failed to create directory: $path")
            }
        }
        createdDirs.add(path)
        if (path == rootCanonical) return
        if (freshRoot) writtenPaths.add(path)
        var cur = dir.parentFile
        while (cur != null && cur.path != rootCanonical) {
            val curPath = cur.path
            val addedDir = createdDirs.add(curPath)
            val addedWritten = if (freshRoot) writtenPaths.add(curPath) else false
            if (!addedDir && !addedWritten) break
            cur = cur.parentFile
        }
    }

    private fun createSymlink(link: String, target: File) {
        try {
            Os.symlink(link, target.path)
        } catch (e: RuntimeException) {
            if (e.message?.contains("not mocked") == true) {
                Files.createSymbolicLink(target.toPath(), Paths.get(link))
            } else {
                throw e
            }
        }
    }

    private fun isSymlink(file: File): Boolean = try {
        OsConstants.S_ISLNK(Os.lstat(file.path).st_mode)
    } catch (_: ErrnoException) {
        false
    } catch (_: Throwable) {
        runCatching { Files.isSymbolicLink(file.toPath()) }.getOrDefault(false)
    }

    private fun deleteIfExists(file: File) {
        if (freshRoot && writtenPaths.add(file.path)) return
        val filePath = file.path
        val prefix = "$filePath/"
        if (inFlightPaths.any { it == filePath || it.startsWith(prefix) }) {
            flushWriterPool()
        }
        try {
            val st = Os.lstat(filePath)
            if (OsConstants.S_ISDIR(st.st_mode)) {
                FeatherRuntimeDownloader.deleteRecursivelySafely(file)
                evictPathPrefix(filePath)
            } else {
                file.delete()
            }
        } catch (_: ErrnoException) {
            // Entry does not exist yet.
        } catch (_: Throwable) {
            val path = file.toPath()
            if (Files.exists(path, LinkOption.NOFOLLOW_LINKS)) {
                if (Files.isDirectory(path, LinkOption.NOFOLLOW_LINKS)) {
                    FeatherRuntimeDownloader.deleteRecursivelySafely(file)
                    evictPathPrefix(filePath)
                } else {
                    file.delete()
                }
            }
        }
    }

    private fun chmod(file: File, mode: Int) {
        try {
            Os.chmod(file.path, mode)
            return
        } catch (e: ErrnoException) {
            if ((mode and 0xE00) != 0 &&
                (e.errno == OsConstants.EPERM || e.errno == OsConstants.EINVAL || e.errno == OsConstants.ENOTSUP)
            ) {
                runCatching { Os.chmod(file.path, mode and 0x1FF) }
            }
            return
        } catch (_: Throwable) {
            // Non-Android JVM fallback (e.g. host Linux unit tests).
        }
        runCatching {
            val perms = EnumSet.noneOf(PosixFilePermission::class.java)
            if ((mode and 0x100) != 0) perms.add(PosixFilePermission.OWNER_READ)
            if ((mode and 0x080) != 0) perms.add(PosixFilePermission.OWNER_WRITE)
            if ((mode and 0x040) != 0) perms.add(PosixFilePermission.OWNER_EXECUTE)
            if ((mode and 0x020) != 0) perms.add(PosixFilePermission.GROUP_READ)
            if ((mode and 0x010) != 0) perms.add(PosixFilePermission.GROUP_WRITE)
            if ((mode and 0x008) != 0) perms.add(PosixFilePermission.GROUP_EXECUTE)
            if ((mode and 0x004) != 0) perms.add(PosixFilePermission.OTHERS_READ)
            if ((mode and 0x002) != 0) perms.add(PosixFilePermission.OTHERS_WRITE)
            if ((mode and 0x001) != 0) perms.add(PosixFilePermission.OTHERS_EXECUTE)
            Files.setPosixFilePermissions(file.toPath(), perms)
        }
    }

    private fun readPosixMode(file: File): Int {
        try {
            return Os.lstat(file.path).st_mode and 0xFFF
        } catch (_: Throwable) {
        }
        return runCatching {
            val perms = Files.getPosixFilePermissions(file.toPath(), LinkOption.NOFOLLOW_LINKS)
            var m = 0
            if (PosixFilePermission.OWNER_READ in perms) m = m or 0x100
            if (PosixFilePermission.OWNER_WRITE in perms) m = m or 0x080
            if (PosixFilePermission.OWNER_EXECUTE in perms) m = m or 0x040
            if (PosixFilePermission.GROUP_READ in perms) m = m or 0x020
            if (PosixFilePermission.GROUP_WRITE in perms) m = m or 0x010
            if (PosixFilePermission.GROUP_EXECUTE in perms) m = m or 0x008
            if (PosixFilePermission.OTHERS_READ in perms) m = m or 0x004
            if (PosixFilePermission.OTHERS_WRITE in perms) m = m or 0x002
            if (PosixFilePermission.OTHERS_EXECUTE in perms) m = m or 0x001
            m
        }.getOrElse { if (file.canExecute()) 0x1ED else 0x1A4 }
    }

    private fun headerName(h: ByteArray): String {
        val name = cString(h, 0, 100)
        val magic = String(h, 257, 5, Charsets.US_ASCII)
        val prefix = if (magic == "ustar") cString(h, 345, 155) else ""
        return if (prefix.isNotEmpty()) "$prefix/$name" else name
    }

    private fun cString(h: ByteArray, off: Int, len: Int): String {
        var end = off
        while (end < off + len && h[end].toInt() != 0) end++
        return String(h, off, end - off, Charsets.UTF_8)
    }

    private fun parseNumber(h: ByteArray, off: Int, len: Int): Long {
        if (len == 0) return 0L
        val first = h[off].toInt() and 0xFF
        if ((first and 0x80) != 0) { // GNU base-256 (signed)
            if ((first and 0x40) != 0) return -1L
            var v = (first and 0x7F).toLong()
            for (i in off + 1 until off + len) {
                if (v > (Long.MAX_VALUE ushr 8)) {
                    throw IOException("Overflowing GNU base-256 tar header number")
                }
                v = (v shl 8) or (h[i].toLong() and 0xFFL)
            }
            return v
        }
        var i = off
        val end = off + len
        while (i < end && (h[i] == ' '.code.toByte() || h[i] == 0.toByte())) i++
        var v = 0L
        var sawDigit = false
        while (i < end) {
            val b = h[i].toInt() and 0xFF
            if (b == 0 || b == ' '.code) break
            if (b < '0'.code || b > '7'.code) {
                throw IOException("Invalid octal digit in tar header field")
            }
            sawDigit = true
            val d = (b - '0'.code).toLong()
            if (v > (Long.MAX_VALUE - d) / 8L) {
                throw IOException("Overflowing octal tar header number")
            }
            v = (v shl 3) or d
            i++
        }
        return if (sawDigit) v else 0L
    }

    private fun verifyChecksum(h: ByteArray): Boolean {
        val expected = try {
            parseNumber(h, 148, 8)
        } catch (_: IOException) {
            return false
        }
        if (expected < 0L) return false
        var unsignedSum = 0L
        var signedSum = 0L
        for (i in 0 until BLOCK) {
            val b = if (i in 148 until 156) ' '.code.toByte() else h[i]
            unsignedSum += (b.toInt() and 0xFF).toLong()
            signedSum += b.toLong()
        }
        return expected == unsignedSum || expected == signedSum
    }

    private fun parsePax(bytes: ByteArray): Map<String, String> {
        val out = HashMap<String, String>()
        var i = 0
        while (i < bytes.size) {
            var sp = i
            while (sp < bytes.size && bytes[sp] != ' '.code.toByte()) sp++
            if (sp == i || sp >= bytes.size) break
            var lenLong = 0L
            var badLen = false
            for (j in i until sp) {
                val c = bytes[j].toInt() and 0xFF
                if (c < '0'.code || c > '9'.code) {
                    badLen = true
                    break
                }
                val d = (c - '0'.code).toLong()
                if (lenLong > (Int.MAX_VALUE.toLong() - d) / 10L) {
                    badLen = true
                    break
                }
                lenLong = lenLong * 10L + d
            }
            if (badLen) break
            val len = lenLong.toInt()
            val headerPrefixLen = sp - i
            if (len < headerPrefixLen + 2 || len > bytes.size - i) break
            if (bytes[i + len - 1] != '\n'.code.toByte()) break
            val kvLen = len - headerPrefixLen - 2 // exclude trailing '\n'
            val record = String(bytes, sp + 1, kvLen, Charsets.UTF_8)
            val eq = record.indexOf('=')
            if (eq > 0) out[record.substring(0, eq)] = record.substring(eq + 1)
            i += len
        }
        return out
    }

    private fun parsePaxSize(raw: String): Long {
        if (raw.isEmpty()) throw IOException("Empty PAX size record")
        if (raw[0] == '-') throw IOException("Negative PAX tar entry size: $raw")
        var v = 0L
        for (c in raw) {
            if (c < '0' || c > '9') throw IOException("Malformed PAX size record: $raw")
            val d = (c - '0').toLong()
            if (v > (Long.MAX_VALUE - d) / 10L) {
                throw IOException("Overflowing PAX size record: $raw")
            }
            v = v * 10L + d
        }
        if (v > Long.MAX_VALUE - BLOCK) {
            throw IOException("Overflowing PAX size record: $raw")
        }
        return v
    }

    private fun readExtBytes(input: InputStream, size: Long): ByteArray {
        if (size !in 1L..MAX_HEADER_STRING_BYTES) {
            throw IOException("Invalid tar extended header length: $size")
        }
        val buf = ByteArray(size.toInt())
        if (!readFully(input, buf)) throw IOException("truncated tar header data")
        skip(input, padded(size) - size)
        return buf
    }

    private fun readString(input: InputStream, size: Long): String {
        val buf = readExtBytes(input, size)
        var end = buf.size
        while (end > 0 && buf[end - 1].toInt() == 0) end--
        return String(buf, 0, end, Charsets.UTF_8)
    }

    /** Writes [size] bytes; page-aligned 4 KiB runs of zeros become sparse holes. */
    private fun copyExactly(input: InputStream, out: FileOutputStream, size: Long) {
        val buf = copyBuffer
        val channel = out.channel
        var left = size
        var hasTrailingHole = false
        while (left > 0L) {
            val len = minOf(buf.size.toLong(), left).toInt()
            if (!readFully(input, buf, len)) throw IOException("truncated tar entry")
            var written = 0
            var block = 0
            while (block + PAGE <= len) {
                if (zeros(buf, block)) {
                    if (block > written) {
                        out.write(buf, written, block - written)
                        hasTrailingHole = false
                    }
                    channel.position(channel.position() + PAGE)
                    hasTrailingHole = true
                    written = block + PAGE
                }
                block += PAGE
            }
            if (len > written) {
                out.write(buf, written, len - written)
                hasTrailingHole = false
            }
            left -= len
        }
        if (hasTrailingHole && size > 0L) {
            channel.write(ByteBuffer.wrap(ByteArray(1)), size - 1)
        }
    }

    private fun zeros(buf: ByteArray, from: Int): Boolean {
        var i = from
        val end = from + PAGE
        while (i < end) {
            if ((
                    buf[i].toInt() or
                        buf[i + 1].toInt() or
                        buf[i + 2].toInt() or
                        buf[i + 3].toInt() or
                        buf[i + 4].toInt() or
                        buf[i + 5].toInt() or
                        buf[i + 6].toInt() or
                        buf[i + 7].toInt()
                    ) != 0
            ) {
                return false
            }
            i += 8
        }
        return true
    }

    private fun readFully(input: InputStream, buf: ByteArray, len: Int = buf.size): Boolean {
        var off = 0
        while (off < len) {
            val n = input.read(buf, off, len - off)
            if (n < 0) {
                if (off == 0) return false
                throw IOException("truncated tar block")
            }
            off += n
        }
        return true
    }

    private fun skip(input: InputStream, n: Long) {
        var left = n
        val buf = copyBuffer
        while (left > 0L) {
            val r = input.read(buf, 0, minOf(buf.size.toLong(), left).toInt())
            if (r < 0) throw IOException("truncated tar padding")
            left -= r
        }
    }

    private fun padded(size: Long): Long = (size + BLOCK - 1) / BLOCK * BLOCK

    companion object {
        private const val BLOCK = 512
        private const val PAGE = 4096
        private const val IO_BUFFER_SIZE = 1 shl 18
        private const val SMALL_FILE_THRESHOLD = 256 * 1024
        private const val WRITER_THREADS = 4
        private const val WRITER_MEMORY_BUDGET = 12 * 1024 * 1024
        private const val BUDGET_UNIT_BYTES = 4096
        private const val WRITER_BUDGET_UNITS = WRITER_MEMORY_BUDGET / BUDGET_UNIT_BYTES
        private const val MAX_POOLED_PER_BUCKET = 32
        private const val PRUNE_FUTURES_THRESHOLD = 256
        private const val MAX_HEADER_STRING_BYTES = 65536L
        private val BUCKET_SIZES = intArrayOf(4096, 16384, 65536, SMALL_FILE_THRESHOLD)

        @Volatile
        private var osWriteAvailable: Boolean = true
    }
}
