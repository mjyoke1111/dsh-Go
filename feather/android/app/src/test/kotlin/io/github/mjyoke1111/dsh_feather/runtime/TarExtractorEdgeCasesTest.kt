package io.github.mjyoke1111.dsh_feather.runtime

import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.io.InterruptedIOException
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.Paths
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.tukaani.xz.LZMA2Options
import org.tukaani.xz.SeekableInputStream
import org.tukaani.xz.XZOutputStream

/**
 * Edge-case parity tests covering all hardened [TarExtractor] behaviors (matching
 * `feather_extract.c`) and [ParallelXZInputStream] failure/cancellation paths.
 */
class TarExtractorEdgeCasesTest {

    private lateinit var tempDir: File

    @Before
    fun setUp() {
        tempDir = Files.createTempDirectory("feather-tar-edge-").toFile()
    }

    @After
    fun tearDown() {
        FeatherRuntimeDownloader.deleteRecursivelySafely(tempDir)
    }

    @Test
    fun paxSizeDoesNotContaminateFollowingGnuLongNameOrExtendedHeaders() {
        val root = File(tempDir, "root-pax-l").apply { mkdirs() }
        val longName = "pax_gnu_combo_0123456789/seg_abcdefghij/seg_klmnopqrst/" +
            "seg_uvwxyz0123/long_payload_file_with_pax_size_over_64k_0123456789.bin"
        val payloadSize = 70_000
        val payload = ByteArray(payloadSize) { i -> ((i * 19 + 7) and 0xFF).toByte() }

        val out = ByteArrayOutputStream()
        // 1. PAX 'x' setting size=70000 (> MAX_HEADER_STRING_BYTES = 65536).
        writeRawEntry(out, "PaxHeader", 'x', encodePax(mapOf("size" to payloadSize.toString())))
        // 2. GNU 'L' longname immediately following PAX 'x': MUST use its own hdrSize, NOT paxSize!
        writeRawEntry(out, "././@LongLink", 'L', (longName + "\u0000").toByteArray(Charsets.UTF_8))
        // 3. Regular file header with hdrSize=0 (relying on pending paxSize=70000).
        val fileHeader = buildRawHeader(name = "placeholder", type = '0', size = 0L, mode = 0x1A4)
        out.write(fileHeader)
        out.write(payload)
        val rem = payload.size % 512
        if (rem != 0) out.write(ByteArray(512 - rem))
        out.write(ByteArray(1024))

        TarExtractor(root).extractDecoded(ByteArrayInputStream(out.toByteArray()))

        val extracted = File(root, longName)
        assertTrue("Expected extracted long-name file", extracted.isFile)
        assertArrayEquals(payload, extracted.readBytes())
    }

    @Test
    fun rejectsCorruptChecksumCorruptOctalAndOverflowingBase256AsIOException() {
        // 1. Corrupt tar header checksum -> IOException.
        val badChecksumHeader = buildRawHeader(name = "file.txt", type = '0', size = 4L).apply {
            this[148] = '9'.code.toByte()
        }
        assertThrows(IOException::class.java) {
            TarExtractor(File(tempDir, "root-bad-cksum").apply { mkdirs() })
                .extractDecoded(ByteArrayInputStream(badChecksumHeader + ByteArray(1536)))
        }

        // 2. Corrupt octal digits in size field (even with valid checksum) -> IOException (NOT NumberFormatException!).
        val badOctalHeader = buildRawHeader(name = "bad-octal.txt", type = '0', size = 0L).apply {
            "00000999999\u0000".toByteArray(Charsets.US_ASCII).copyInto(this, 124)
            finalizeChecksum(this)
        }
        val octalErr = assertThrows(IOException::class.java) {
            TarExtractor(File(tempDir, "root-bad-octal").apply { mkdirs() })
                .extractDecoded(ByteArrayInputStream(badOctalHeader + ByteArray(1024)))
        }
        assertTrue(octalErr.message.orEmpty().contains("octal", ignoreCase = true))

        // 3. Overflowing positive GNU base-256 size (> Long.MAX_VALUE) -> IOException.
        val overflowBase256Header = buildRawHeader(name = "overflow.bin", type = '0', size = 0L).apply {
            for (i in 124 until 136) this[i] = 0
            this[124] = 0x80.toByte()
            this[125] = 0x01.toByte() // 2^80 > Long.MAX_VALUE
            finalizeChecksum(this)
        }
        assertThrows(IOException::class.java) {
            TarExtractor(File(tempDir, "root-base256-ovf").apply { mkdirs() })
                .extractDecoded(ByteArrayInputStream(overflowBase256Header + ByteArray(1024)))
        }
    }

    @Test
    fun hardlinkChecksSelfBeforeDeleteAndInheritsSourceExecutableMode() {
        val root = File(tempDir, "root-hardlink").apply { mkdirs() }
        val tar = buildTar(
            listOf(
                TarSpec.dir("usr"),
                TarSpec.dir("usr/bin"),
                TarSpec.symlink("bin", "usr/bin"),
                TarSpec.file("usr/bin/app", "#!/bin/sh\necho hi\n".toByteArray(), mode = 0x1ED), // 0755
                // Self-hardlink must NOT delete source!
                TarSpec.hardlink("usr/bin/app", "usr/bin/app", mode = 0),
                // Usr-merge alias self-hardlink must NOT delete source!
                TarSpec.hardlink("bin/app", "usr/bin/app", mode = 0),
                // Normal hardlink with mode=0 must inherit executable permission from source!
                TarSpec.hardlink("usr/bin/app_copy", "usr/bin/app", mode = 0),
            ),
        )

        TarExtractor(root).extractDecoded(ByteArrayInputStream(tar))

        val orig = File(root, "usr/bin/app")
        val copy = File(root, "usr/bin/app_copy")
        assertTrue("Self-hardlink must not delete original file", orig.isFile)
        assertEquals("#!/bin/sh\necho hi\n", orig.readText())
        assertTrue("Original executable bit preserved", orig.canExecute())
        assertTrue("Hardlink copy exists", copy.isFile)
        assertEquals("#!/bin/sh\necho hi\n", copy.readText())
        assertTrue("Hardlink with mode=0 must inherit executable bit", copy.canExecute())
    }

    @Test
    fun directoryEntryUnlinksPreexistingSymlinkAndFileWithoutTouchingOutside() {
        val root = File(tempDir, "root-dir-replace").apply { mkdirs() }
        val outside = File(tempDir, "outside-dir").apply { mkdirs() }
        val outsideSecret = File(outside, "secret.txt").apply { writeText("KEEP_UNTOUCHED") }

        // Pre-populate non-fresh root with symlink pointing outside and a regular file.
        Files.createSymbolicLink(File(root, "pre_sym_dir").toPath(), Paths.get(outside.absolutePath))
        File(root, "was_regular_file").writeText("old-file")

        val tar = buildTar(
            listOf(
                TarSpec.dir("pre_sym_dir", mode = 0x1ED),
                TarSpec.file("pre_sym_dir/local.txt", "safe-local".toByteArray()),
                TarSpec.dir("was_regular_file", mode = 0x1ED),
                TarSpec.file("was_regular_file/child.txt", "now-in-dir".toByteArray()),
            ),
        )

        TarExtractor(root).extractDecoded(ByteArrayInputStream(tar))

        assertFalse(Files.isSymbolicLink(File(root, "pre_sym_dir").toPath()))
        assertTrue(Files.isDirectory(File(root, "pre_sym_dir").toPath(), LinkOption.NOFOLLOW_LINKS))
        assertEquals("safe-local", File(root, "pre_sym_dir/local.txt").readText())
        assertFalse(File(outside, "local.txt").exists())
        assertEquals("KEEP_UNTOUCHED", outsideSecret.readText())

        assertTrue(Files.isDirectory(File(root, "was_regular_file").toPath(), LinkOption.NOFOLLOW_LINKS))
        assertEquals("now-in-dir", File(root, "was_regular_file/child.txt").readText())
    }

    @Test
    fun rejectsAbsolutePathsInsteadOfSilentlyStrippingLeadingSlash() {
        val root = File(tempDir, "root-abs").apply { mkdirs() }
        val tar = buildTar(
            listOf(
                TarSpec.file("/etc/passwd", "evil-abs".toByteArray()),
                TarSpec.file("///nested/abs.txt", "evil-abs-2".toByteArray()),
                TarSpec.file("./relative/ok.txt", "safe-rel".toByteArray()),
            ),
        )

        TarExtractor(root).extractDecoded(ByteArrayInputStream(tar))

        assertFalse(File(root, "etc/passwd").exists())
        assertFalse(File(root, "nested/abs.txt").exists())
        assertEquals("safe-rel", File(root, "relative/ok.txt").readText())
    }

    @Test
    fun ensureDirFlushesInFlightSmallFilesAndDetectsFileDirConflict() {
        val root = File(tempDir, "root-conflict").apply { mkdirs() }
        val tar = buildTar(
            listOf(
                TarSpec.file("conflict_node", "regular-file".toByteArray()),
                TarSpec.file("conflict_node/child.txt", "impossible-child".toByteArray()),
            ),
        )

        assertThrows(IOException::class.java) {
            TarExtractor(root).extractDecoded(ByteArrayInputStream(tar))
        }
    }

    @Test
    fun paxParsesRawByteLengthsWithMultiByteUtf8MissingNewlineAndStrictSize() {
        // 1. Multi-byte UTF-8 PAX path (byte length > char length) must extract cleanly.
        val rootUtf8 = File(tempDir, "root-pax-utf8").apply { mkdirs() }
        val utf8Name = "dir/日本語_🚀.txt"
        val utf8Tar = buildTar(
            listOf(
                TarSpec.pax(mapOf("path" to utf8Name)),
                TarSpec.file("fallback.txt", "utf8-ok".toByteArray()),
            ),
        )
        TarExtractor(rootUtf8).extractDecoded(ByteArrayInputStream(utf8Tar))
        assertEquals("utf8-ok", File(rootUtf8, utf8Name).readText())

        // 2. PAX record missing trailing '\n' must NOT corrupt extraction.
        val rootNoNl = File(tempDir, "root-pax-nonl").apply { mkdirs() }
        val badPaxBytes = "16 path=ignored.txX".toByteArray(Charsets.US_ASCII)
        val out = ByteArrayOutputStream()
        writeRawEntry(out, "PaxHeader", 'x', badPaxBytes)
        writeRawEntry(out, "actual.txt", '0', "kept".toByteArray())
        out.write(ByteArray(1024))
        TarExtractor(rootNoNl).extractDecoded(ByteArrayInputStream(out.toByteArray()))
        assertFalse(File(rootNoNl, "ignored.tx").exists())
        assertEquals("kept", File(rootNoNl, "actual.txt").readText())

        // 3. Strict PAX size validation rejects malformed, empty, negative, and overflowing values.
        for (badSize in listOf("notanumber", "", "-5", "12x4", "99999999999999999999999", Long.MAX_VALUE.toString())) {
            val badTar = buildTar(
                listOf(
                    TarSpec.pax(mapOf("size" to badSize)),
                    TarSpec.file("f.txt", "x".toByteArray()),
                ),
            )
            assertThrows("Expected IOException for PAX size='$badSize'", IOException::class.java) {
                TarExtractor(File(tempDir, "root-bad-pax-${badSize.hashCode()}").apply { mkdirs() })
                    .extractDecoded(ByteArrayInputStream(badTar))
            }
        }
    }

    @Test
    fun parallelXzHandlesCorruptTruncatedPostCloseAndInterruptedStreams() {
        val blocks = listOf(
            ByteArray(32 * 1024) { ((it * 7 + 1) and 0xFF).toByte() },
            ByteArray(32 * 1024) { ((it * 13 + 2) and 0xFF).toByte() },
            ByteArray(32 * 1024) { ((it * 17 + 3) and 0xFF).toByte() },
            ByteArray(32 * 1024) { ((it * 23 + 4) and 0xFF).toByte() },
        )
        val validXz = buildMultiBlockXz(blocks)

        // 1. Corrupt magic -> IOException.
        assertThrows(IOException::class.java) {
            ParallelXZInputStream.open(
                factory = { SeekableBytes(byteArrayOf(1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12)) },
                workersCount = 4,
            ).use { it.readBytes() }
        }

        // 2. Corrupted payload inside multi-block XZ -> IOException with probeHeaders=false and true.
        val corrupted = validXz.copyOf()
        val mid = corrupted.size / 2
        corrupted[mid] = (corrupted[mid].toInt() xor 0xFF).toByte()
        corrupted[mid + 1] = (corrupted[mid + 1].toInt() xor 0xAA).toByte()
        for (probe in listOf(false, true)) {
            assertThrows(IOException::class.java) {
                ParallelXZInputStream.open(
                    factory = { SeekableBytes(corrupted) },
                    probeHeaders = probe,
                    workersCount = 4,
                ).use { it.readBytes() }
            }
        }

        // 3. Truncated XZ stream -> IOException.
        val truncated = validXz.copyOf(validXz.size * 2 / 3)
        assertThrows(IOException::class.java) {
            ParallelXZInputStream.open(
                factory = { SeekableBytes(truncated) },
                probeHeaders = false,
                workersCount = 4,
            ).use { it.readBytes() }
        }

        // 4. Mid-stream close() cancels workers cleanly and subsequent read() throws IOException.
        val stream = ParallelXZInputStream.open(
            factory = { SeekableBytes(validXz) },
            probeHeaders = false,
            workersCount = 4,
        )
        val firstBuf = ByteArray(1024)
        assertTrue(stream.read(firstBuf) > 0)
        stream.close()
        // Idempotent second close + read-after-close error.
        stream.close()
        assertThrows(IOException::class.java) {
            stream.read(firstBuf)
        }

        // 5. Thread interruption during read throws InterruptedIOException and preserves interrupt status.
        val gate = CountDownLatch(1)
        val interruptedErr = AtomicReference<Throwable?>(null)
        val wasInterruptedAfter = AtomicReference<Boolean>(false)
        val blockingStream = ParallelXZInputStream.open(
            factory = { SlowSeekableBytes(validXz, gate) },
            probeHeaders = false,
            workersCount = 2,
        )
        val readerThread = Thread {
            try {
                blockingStream.read(ByteArray(128))
            } catch (t: Throwable) {
                interruptedErr.set(t)
                wasInterruptedAfter.set(Thread.currentThread().isInterrupted)
            }
        }
        try {
            readerThread.start()
            Thread.sleep(60L)
            readerThread.interrupt()
            readerThread.join(5_000L)
            assertFalse("Reader thread must exit promptly on interrupt", readerThread.isAlive)
            assertTrue(
                "Expected InterruptedIOException, got ${interruptedErr.get()}",
                interruptedErr.get() is InterruptedIOException,
            )
            assertEquals(true, wasInterruptedAfter.get())
        } finally {
            gate.countDown()
            runCatching { blockingStream.close() }
        }
    }

    private fun buildMultiBlockXz(blocks: List<ByteArray>): ByteArray {
        val baos = ByteArrayOutputStream()
        XZOutputStream(baos, LZMA2Options(1)).use { xz ->
            for (block in blocks) {
                xz.write(block)
                xz.endBlock()
            }
        }
        return baos.toByteArray()
    }

    private open class SeekableBytes(protected val data: ByteArray) : SeekableInputStream() {
        protected var pos: Long = 0L
        override fun length(): Long = data.size.toLong()
        override fun position(): Long = pos
        override fun seek(p: Long) {
            if (p < 0L) throw IOException("Negative seek: $p")
            pos = p
        }
        override fun read(): Int = if (pos >= data.size) -1 else data[(pos++).toInt()].toInt() and 0xFF
        override fun read(buf: ByteArray, off: Int, len: Int): Int {
            if (len == 0) return 0
            if (pos >= data.size) return -1
            val count = minOf(len.toLong(), data.size.toLong() - pos).toInt()
            System.arraycopy(data, pos.toInt(), buf, off, count)
            pos += count
            return count
        }
    }

    private class SlowSeekableBytes(
        data: ByteArray,
        private val gate: CountDownLatch,
    ) : SeekableBytes(data) {
        @Volatile private var blockReads = false

        override fun seek(p: Long) {
            super.seek(p)
            // After header/index parsing finishes (constructor seeks near end), gate block reads on worker threads.
            if (Thread.currentThread().name.startsWith("feather-xz-")) {
                blockReads = true
            }
        }

        private fun awaitIfBlocked() {
            if (blockReads) {
                try {
                    gate.await(5, TimeUnit.SECONDS)
                } catch (ie: InterruptedException) {
                    Thread.currentThread().interrupt()
                    throw InterruptedIOException("interrupted").apply { initCause(ie) }
                }
            }
        }

        override fun read(): Int {
            awaitIfBlocked()
            return super.read()
        }

        override fun read(buf: ByteArray, off: Int, len: Int): Int {
            awaitIfBlocked()
            return super.read(buf, off, len)
        }
    }

    private data class TarSpec(
        val name: String,
        val type: Char,
        val data: ByteArray = ByteArray(0),
        val linkTarget: String = "",
        val mode: Int = 0x1A4,
    ) {
        companion object {
            fun file(name: String, data: ByteArray, mode: Int = 0x1A4) =
                TarSpec(name = name, type = '0', data = data, mode = mode)

            fun dir(name: String, mode: Int = 0x1ED) =
                TarSpec(name = name, type = '5', mode = mode)

            fun symlink(name: String, target: String) =
                TarSpec(name = name, type = '2', linkTarget = target, mode = 0x1FF)

            fun hardlink(name: String, target: String, mode: Int = 0) =
                TarSpec(name = name, type = '1', linkTarget = target, mode = mode)

            fun pax(records: Map<String, String>) =
                TarSpec(name = "PaxHeader", type = 'x', data = encodePax(records), mode = 0x1A4)

            fun encodePax(records: Map<String, String>): ByteArray {
                val out = ByteArrayOutputStream()
                for ((k, v) in records) {
                    val body = " $k=$v\n".toByteArray(Charsets.UTF_8)
                    var len = body.size + 1
                    while (len.toString().length + body.size != len) {
                        len = len.toString().length + body.size
                    }
                    out.write(len.toString().toByteArray(Charsets.US_ASCII))
                    out.write(body)
                }
                return out.toByteArray()
            }
        }
    }

    private fun encodePax(records: Map<String, String>): ByteArray = TarSpec.encodePax(records)

    private fun writeRawEntry(out: ByteArrayOutputStream, name: String, type: Char, data: ByteArray, mode: Int = 0x1A4) {
        val header = buildRawHeader(name, type, data.size.toLong(), mode)
        out.write(header)
        if (data.isNotEmpty()) {
            out.write(data)
            val rem = data.size % 512
            if (rem != 0) out.write(ByteArray(512 - rem))
        }
    }

    private fun buildRawHeader(
        name: String,
        type: Char,
        size: Long,
        mode: Int = 0x1A4,
        linkTarget: String = "",
    ): ByteArray {
        val header = ByteArray(512)
        writeAscii(header, 0, 100, name)
        writeAscii(header, 100, 8, "%07o\u0000".format(mode))
        writeAscii(header, 108, 8, "0000000\u0000")
        writeAscii(header, 116, 8, "0000000\u0000")
        writeAscii(header, 124, 12, "%011o\u0000".format(size))
        writeAscii(header, 136, 12, "00000000000\u0000")
        header[156] = type.code.toByte()
        if (linkTarget.isNotEmpty()) {
            writeAscii(header, 157, 100, linkTarget)
        }
        writeAscii(header, 257, 6, "ustar\u0000")
        writeAscii(header, 263, 2, "00")
        finalizeChecksum(header)
        return header
    }

    private fun finalizeChecksum(header: ByteArray) {
        for (i in 148 until 156) header[i] = ' '.code.toByte()
        var sum = 0
        for (b in header) sum += b.toInt() and 0xFF
        writeAscii(header, 148, 8, "%06o\u0000 ".format(sum))
    }

    private fun buildTar(entries: List<TarSpec>): ByteArray {
        val out = ByteArrayOutputStream()
        for (entry in entries) {
            val header = buildRawHeader(
                name = entry.name,
                type = entry.type,
                size = entry.data.size.toLong(),
                mode = entry.mode,
                linkTarget = entry.linkTarget,
            )
            out.write(header)
            if (entry.data.isNotEmpty()) {
                out.write(entry.data)
                val rem = entry.data.size % 512
                if (rem != 0) out.write(ByteArray(512 - rem))
            }
        }
        out.write(ByteArray(1024))
        return out.toByteArray()
    }

    private fun writeAscii(dest: ByteArray, off: Int, maxLen: Int, text: String) {
        val bytes = text.toByteArray(Charsets.UTF_8)
        System.arraycopy(bytes, 0, dest, off, minOf(bytes.size, maxLen))
    }
}
