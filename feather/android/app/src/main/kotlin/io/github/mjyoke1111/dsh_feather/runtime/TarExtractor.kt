package io.github.mjyoke1111.dsh_feather.runtime

import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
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
import java.util.zip.GZIPInputStream
import org.tukaani.xz.XZInputStream

/**
 * Streaming tar extractor for the rootfs bundle (.tar.xz / .tar.gz / .tar).
 *
 * Handles ustar, GNU long names ('L'/'K'), and pax headers ('x'); restores file modes
 * and symlinks; converts hardlinks into file copies; writes aligned 4 KiB runs of zeros
 * as sparse holes; skips device nodes and FIFOs (PRoot/Tawcroot bind host /dev).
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
        decoded.buffered(IO_BUFFER_SIZE).use {
            readArchive(it)
            // Consume trailing tar padding so the full underlying stream finishes cleanly.
            while (it.read(copyBuffer) >= 0) {}
        }
        // Restore directory modes last so read-only directories can still be populated.
        for ((dir, mode) in deferredDirModes.asReversed()) chmod(dir, mode)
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
            if (!readFully(input, header)) break
            if (header.all { it.toInt() == 0 }) {
                if (++zeroBlocks >= 2) break
                continue
            }
            zeroBlocks = 0
            val type = header[156].toInt().toChar()
            var size = paxSize ?: parseNumber(header, 124, 12)
            when (type) {
                'L' -> {
                    longName = readString(input, size)
                    continue
                }
                'K' -> {
                    longLink = readString(input, size)
                    continue
                }
                'x' -> {
                    val pax = parsePax(readString(input, size))
                    paxPath = pax["path"]
                    paxLink = pax["linkpath"]
                    paxSize = pax["size"]?.toLongOrNull()
                    continue
                }
                'g' -> {
                    skip(input, padded(size))
                    continue
                }
            }
            val name = paxPath ?: longName ?: headerName(header)
            val link = paxLink ?: longLink ?: cString(header, 157, 100)
            longName = null
            longLink = null
            paxPath = null
            paxLink = null
            paxSize = null
            val mode = parseNumber(header, 100, 8).toInt() and 0xFFF
            val target = resolve(name)
            if (target == null) {
                skip(input, padded(size))
                continue
            }
            when (type) {
                '5' -> {
                    ensureDir(target)
                    deferredDirModes += target to (if (mode == 0) 0x1ED else mode) // 0755
                }
                '2' -> {
                    target.parentFile?.let(::ensureDir)
                    deleteIfExists(target)
                    createSymlink(link, target)
                    // Invalidate cached directory verifications whenever any symlink is created.
                    verifiedParents.clear()
                    createdDirs.clear()
                }
                '1' -> {
                    val source = resolve(link)
                    target.parentFile?.let(::ensureDir)
                    deleteIfExists(target)
                    if (source != null && source.isFile) {
                        FileInputStream(source).use { src ->
                            FileOutputStream(target).use { src.copyTo(it, IO_BUFFER_SIZE) }
                        }
                        chmod(target, mode)
                    }
                }
                '0', '\u0000', '7' -> {
                    target.parentFile?.let(::ensureDir)
                    deleteIfExists(target)
                    FileOutputStream(target).use { out -> copyExactly(input, out, size) }
                    skip(input, padded(size) - size)
                    chmod(target, if (mode == 0) 0x1A4 else mode) // 0644
                    size = 0
                    continue
                }
                else -> Unit // '3' char dev, '4' block dev, '6' FIFO: skipped
            }
            skip(input, padded(size))
        }
    }

    /** Maps an archive path into [root]; rejects any path escaping [root]. */
    private fun resolve(name: String): File? {
        val clean = name.trimStart('/').removePrefix("./").trimEnd('/')
        if (clean.isEmpty() || clean == "." || clean == "..") return null
        if (clean.split('/').any { it == ".." }) return null
        val file = File(root, clean)
        val parent = file.parentFile ?: return null
        val parentPath = parent.path
        if (parentPath !in verifiedParents) {
            val parentCanonical = parent.canonicalPath
            if (parentCanonical != rootCanonical && !parentCanonical.startsWith("$rootCanonical/")) return null
            verifiedParents.add(parentPath)
        }
        return file
    }

    private fun ensureDir(dir: File) {
        val path = dir.path
        if (!createdDirs.add(path)) return
        dir.mkdirs()
        if (path == root.path) return
        if (freshRoot) writtenPaths.add(path)
        var cur = dir.parentFile
        while (cur != null && cur.path != root.path) {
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

    private fun deleteIfExists(file: File) {
        if (freshRoot && writtenPaths.add(file.path)) return
        try {
            val st = Os.lstat(file.path)
            if (OsConstants.S_ISDIR(st.st_mode)) {
                file.deleteRecursively()
                createdDirs.clear()
            } else {
                file.delete()
            }
        } catch (_: ErrnoException) {
            // Entry does not exist yet.
        } catch (_: Throwable) {
            val path = file.toPath()
            if (Files.exists(path, LinkOption.NOFOLLOW_LINKS)) {
                if (Files.isDirectory(path, LinkOption.NOFOLLOW_LINKS)) {
                    file.deleteRecursively()
                    createdDirs.clear()
                } else {
                    file.delete()
                }
            }
        }
    }

    private fun chmod(file: File, mode: Int) {
        try {
            Os.chmod(file.path, mode)
        } catch (_: Throwable) {
        }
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
        if (h[off].toInt() and 0x80 != 0) { // GNU base-256
            var v = (h[off].toLong() and 0x7F)
            for (i in off + 1 until off + len) v = (v shl 8) or (h[i].toLong() and 0xFF)
            return v
        }
        val s = cString(h, off, len).trim()
        return if (s.isEmpty()) 0L else s.toLong(8)
    }

    private fun parsePax(text: String): Map<String, String> {
        val out = HashMap<String, String>()
        var i = 0
        val bytes = text.toByteArray(Charsets.UTF_8)
        while (i < bytes.size) {
            var sp = i
            while (sp < bytes.size && bytes[sp] != ' '.code.toByte()) sp++
            val len = String(bytes, i, sp - i, Charsets.US_ASCII).toIntOrNull() ?: break
            val recordLen = len - (sp - i) - 2 // minus trailing \n
            if (recordLen < 0 || sp + 1 + recordLen > bytes.size) break
            val record = String(bytes, sp + 1, recordLen, Charsets.UTF_8)
            val eq = record.indexOf('=')
            if (eq > 0) out[record.substring(0, eq)] = record.substring(eq + 1)
            i += len
        }
        return out
    }

    private fun readString(input: InputStream, size: Long): String {
        val buf = ByteArray(size.toInt())
        if (!readFully(input, buf)) throw IOException("truncated tar header data")
        skip(input, padded(size) - size)
        var end = buf.size
        while (end > 0 && buf[end - 1].toInt() == 0) end--
        return String(buf, 0, end, Charsets.UTF_8)
    }

    /** Writes [size] bytes; page-aligned 4 KiB runs of zeros become sparse holes. */
    private fun copyExactly(input: InputStream, out: FileOutputStream, size: Long) {
        val buf = copyBuffer
        val channel = out.channel
        var left = size
        while (left > 0L) {
            val len = minOf(buf.size.toLong(), left).toInt()
            if (!readFully(input, buf, len)) throw IOException("truncated tar entry")
            var written = 0
            var block = 0
            while (block + PAGE <= len) {
                if (zeros(buf, block)) {
                    if (block > written) out.write(buf, written, block - written)
                    channel.position(channel.position() + PAGE)
                    written = block + PAGE
                }
                block += PAGE
            }
            if (len > written) out.write(buf, written, len - written)
            left -= len
        }
        if (channel.size() < size) {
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
    }
}
