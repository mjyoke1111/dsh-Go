package io.github.mjyoke1111.dsh_feather.runtime

import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.io.InterruptedIOException
import java.lang.reflect.InvocationTargetException
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.attribute.PosixFilePermission
import java.nio.file.attribute.PosixFilePermissions
import java.security.MessageDigest
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CyclicBarrier
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Assume
import org.junit.Before
import org.junit.Test

/**
 * Real JVM <-> JNI <-> C (`libfeather_extract.so`) integration tests.
 *
 * On Linux hosts `buildHostNativeExtractor` compiles the native shared library
 * automatically; when `-Dfeather.requireHostJni=true` is set, missing JNI fails
 * hard instead of skipping.
 */
class NativeExtractorJniTest {

    private lateinit var tempDir: File

    @Before
    fun setUp() {
        tempDir = Files.createTempDirectory("feather-jni-test-").toFile()
    }

    @After
    fun tearDown() {
        FeatherRuntimeDownloader.deleteRecursivelySafely(tempDir)
    }

    private fun requireNativeExtractor() {
        val required = System.getProperty("feather.requireHostJni")?.equals("true", ignoreCase = true) == true
        if (required) {
            assertTrue(
                "Host JNI libfeather_extract.so is required (-Dfeather.requireHostJni=true) " +
                    "but failed to load: ${NativeExtractor.loadError}",
                NativeExtractor.isAvailable,
            )
        } else {
            Assume.assumeTrue(
                "Host JNI libfeather_extract.so not loaded (${NativeExtractor.loadError}); skipping JNI tests",
                NativeExtractor.isAvailable,
            )
        }
    }

    @Test
    fun extractsFullRootfsFeaturesEndToEndAcrossRealJni() {
        requireNativeExtractor()

        val destDir = File(tempDir, "rootfs").apply { mkdirs() }
        // Pre-populate a nested 0555 read-only directory tree to verify JNI delete_path_safely() overwrite.
        val roDir = File(destDir, "ro_dir").apply { mkdirs() }
        val roSub = File(roDir, "nested").apply { mkdirs() }
        File(roDir, "top.txt").writeText("old-top")
        File(roSub, "deep.txt").writeText("old-deep")
        val roPerms = PosixFilePermissions.fromString("r-xr-xr-x")
        Files.setPosixFilePermissions(roSub.toPath(), roPerms)
        Files.setPosixFilePermissions(roDir.toPath(), roPerms)

        // >256 KiB sparse-hole payload (300 KiB with aligned 4 KiB all-zero pages + trailing zero page).
        val sparseData = ByteArray(300 * 1024)
        for (i in 0 until 4096) sparseData[i] = ((i * 7 + 3) and 0xFF).toByte()
        for (i in 12288 until 20000) sparseData[i] = ((i * 13 + 5) and 0xFF).toByte()
        for (i in 262144 until 270000) sparseData[i] = ((i * 29 + 11) and 0xFF).toByte()

        val tarBytes = buildTar(
            listOf(
                TarEntry.dir("etc", mode = 0x1ED),
                TarEntry.file("etc/hello.txt", "hello-real-jni".toByteArray(), mode = 0x1A4),
                TarEntry.file("etc/empty.txt", ByteArray(0), mode = 0x1A4),
                TarEntry.dir("usr", mode = 0x1ED),
                TarEntry.dir("usr/bin", mode = 0x1ED),
                TarEntry.symlink("bin", "usr/bin"),
                TarEntry.file("usr/bin/tool", "#!/bin/sh\necho v1\n".toByteArray(), mode = 0x1ED),
                // Overwrite via usr-merge symlink `bin/tool` -> must canonicalize into `usr/bin/tool`.
                TarEntry.file("bin/tool", "#!/bin/sh\necho v2\n".toByteArray(), mode = 0x1ED),
                // SUID executable mode (04755): exec bits (0755) must survive on all filesystems.
                TarEntry.file("usr/bin/passwd", "#!/bin/sh\necho pw\n".toByteArray(), mode = 0x9ED),
                // Hardlink with mode=0 must inherit executable permission from source.
                TarEntry.hardlink("usr/bin/tool_hl", "usr/bin/tool", mode = 0),
                TarEntry.file("opt/blob.bin", sparseData, mode = 0x1A4),
                // Replace pre-existing 0555 read-only directory tree with a regular file.
                TarEntry.file("ro_dir", "replaced-0555-dir".toByteArray(), mode = 0x1A4),
            ),
        )
        val archive = writeZstFile("full.tar.zst", tarBytes)

        NativeExtractor.extractZstdTar(archiveFile = archive, destDir = destDir, workers = 4)

        assertEquals("hello-real-jni", File(destDir, "etc/hello.txt").readText())
        assertEquals(0L, File(destDir, "etc/empty.txt").length())
        assertTrue(Files.isSymbolicLink(File(destDir, "bin").toPath()))
        assertEquals("usr/bin", Files.readSymbolicLink(File(destDir, "bin").toPath()).toString())
        assertEquals("#!/bin/sh\necho v2\n", File(destDir, "usr/bin/tool").readText())
        assertTrue(File(destDir, "usr/bin/tool").canExecute())

        val passwdPerms = Files.getPosixFilePermissions(File(destDir, "usr/bin/passwd").toPath())
        assertTrue(PosixFilePermission.OWNER_EXECUTE in passwdPerms)
        assertTrue(PosixFilePermission.GROUP_EXECUTE in passwdPerms)
        assertTrue(PosixFilePermission.OTHERS_EXECUTE in passwdPerms)

        val toolHl = File(destDir, "usr/bin/tool_hl")
        assertEquals("#!/bin/sh\necho v2\n", toolHl.readText())
        assertTrue("Hardlink with mode=0 must inherit executable bit", toolHl.canExecute())

        val extractedBlob = File(destDir, "opt/blob.bin")
        assertEquals(sparseData.size.toLong(), extractedBlob.length())
        assertArrayEquals(sparseData, extractedBlob.readBytes())

        assertTrue(Files.isRegularFile(roDir.toPath(), LinkOption.NOFOLLOW_LINKS))
        assertEquals("replaced-0555-dir", roDir.readText())
        assertEquals(0, NativeExtractor.activeCallbackCount())
    }

    @Test
    fun progressCallbackAdvancesMonotonicallyAcrossRealJni() {
        requireNativeExtractor()

        val payload = ByteArray(10 * 1024) { ((it * 17 + 5) and 0xFF).toByte() }
        val entries = (0 until 260).map { idx ->
            TarEntry.file("pkg_${idx / 50}/file_$idx.dat", payload, mode = 0x1A4)
        }
        val archive = writeZstFile("progress.tar.zst", buildTar(entries))
        val destDir = File(tempDir, "dest-progress")
        val events = CopyOnWriteArrayList<Triple<Long, Long, Int>>()

        NativeExtractor.extractZstdTar(
            archiveFile = archive,
            destDir = destDir,
            workers = 4,
            onProgress = { readBytes, totalBytes, entryCount ->
                events += Triple(readBytes, totalBytes, entryCount)
            },
        )

        assertTrue("Expected >= 2 JNI progress callbacks for >2.5 MiB archive, got ${events.size}", events.size >= 2)
        val expectedTotal = archive.length()
        for (i in events.indices) {
            val (read, total, count) = events[i]
            assertEquals(expectedTotal, total)
            assertTrue("readBytes must be in 0..total, got $read", read in 0L..expectedTotal)
            assertTrue("entries must be non-negative, got $count", count >= 0)
            if (i > 0) {
                assertTrue("readBytes regressed: ${events[i - 1].first} -> $read", read >= events[i - 1].first)
                assertTrue("entries regressed: ${events[i - 1].third} -> $count", count >= events[i - 1].third)
            }
        }
        assertTrue("Final reported entries must be > 0", events.last().third > 0)
        assertEquals(0, NativeExtractor.activeCallbackCount())
    }

    @Test
    fun midStreamCancellationThrowsInterruptedIOExceptionAndCleansCallbacks() {
        requireNativeExtractor()

        val payload = ByteArray(12 * 1024) { (it and 0xFF).toByte() }
        val entries = (0 until 260).map { idx ->
            TarEntry.file("batch/item_$idx.bin", payload, mode = 0x1A4)
        }
        val archive = writeZstFile("cancel.tar.zst", buildTar(entries))

        // 1. Pre-cancelled before entering JNI.
        assertThrows(InterruptedIOException::class.java) {
            NativeExtractor.extractZstdTar(
                archiveFile = archive,
                destDir = File(tempDir, "dest-precancel"),
                isCancelled = { true },
            )
        }
        assertEquals(0, NativeExtractor.activeCallbackCount())

        // 2. Cancelled mid-stream inside real JNI progress callback.
        val cancelled = AtomicBoolean(false)
        val progressCalls = AtomicInteger(0)
        assertThrows(InterruptedIOException::class.java) {
            NativeExtractor.extractZstdTar(
                archiveFile = archive,
                destDir = File(tempDir, "dest-midcancel"),
                workers = 4,
                isCancelled = { cancelled.get() },
                onProgress = { _, _, _ ->
                    if (progressCalls.incrementAndGet() >= 1) {
                        cancelled.set(true)
                    }
                },
            )
        }
        assertTrue("Expected at least one JNI progress callback before cancel", progressCalls.get() >= 1)
        assertEquals(0, NativeExtractor.activeCallbackCount())
    }

    @Test
    fun exceptionThrownInsideKotlinProgressCallbackPropagatesCleanlyWithoutLeaking() {
        requireNativeExtractor()

        val payload = ByteArray(10 * 1024) { ((it * 13) and 0xFF).toByte() }
        val entries = (0 until 200).map { idx ->
            TarEntry.file("dir/file_$idx.bin", payload, mode = 0x1A4)
        }
        val archive = writeZstFile("throw-cb.tar.zst", buildTar(entries))

        val thrown = assertThrows(IllegalStateException::class.java) {
            NativeExtractor.extractZstdTar(
                archiveFile = archive,
                destDir = File(tempDir, "dest-throw"),
                workers = 4,
                onProgress = { _, _, _ ->
                    throw IllegalStateException("boom from kotlin progress")
                },
            )
        }
        assertEquals("boom from kotlin progress", thrown.message)
        assertEquals(0, NativeExtractor.activeCallbackCount())

        // Follow-up extraction must succeed cleanly, proving JNI state and callback map are intact.
        val followUpArchive = writeZstFile(
            "followup.tar.zst",
            buildTar(listOf(TarEntry.file("ok.txt", "still-healthy".toByteArray(), mode = 0x1A4))),
        )
        val followUpDest = File(tempDir, "dest-followup")
        NativeExtractor.extractZstdTar(followUpArchive, followUpDest)
        assertEquals("still-healthy", File(followUpDest, "ok.txt").readText())
        assertEquals(0, NativeExtractor.activeCallbackCount())
    }

    @Test
    fun enforcesSecurityAndPropagatesNativeErrorsWithMessages() {
        requireNativeExtractor()

        // 1. Tar-Slip, absolute paths, and symlink escapes must be blocked without touching outside files.
        val outsideDir = File(tempDir, "outside").apply { mkdirs() }
        val destSec = File(tempDir, "dest-sec").apply { mkdirs() }
        val secArchive = writeZstFile(
            "security.tar.zst",
            buildTar(
                listOf(
                    TarEntry.file("../escape.txt", "nope".toByteArray(), mode = 0x1A4),
                    TarEntry.file("/etc/abs-escape.txt", "nope".toByteArray(), mode = 0x1A4),
                    TarEntry.symlink("esc", outsideDir.absolutePath),
                    TarEntry.file("esc/pwned.txt", "escaped".toByteArray(), mode = 0x1A4),
                    TarEntry.file("safe/ok.txt", "clean".toByteArray(), mode = 0x1A4),
                ),
            ),
        )
        NativeExtractor.extractZstdTar(secArchive, destSec)
        assertFalse(File(tempDir, "escape.txt").exists())
        assertFalse(File(destSec, "etc/abs-escape.txt").exists())
        assertFalse(File(outsideDir, "pwned.txt").exists())
        assertEquals("clean", File(destSec, "safe/ok.txt").readText())

        // 2. Corrupt .tar.zst must throw IOException with non-empty C error message.
        val corruptFile = File(tempDir, "corrupt.tar.zst").apply {
            writeBytes(byteArrayOf(0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07))
        }
        val corruptErr = assertThrows(IOException::class.java) {
            NativeExtractor.extractZstdTar(corruptFile, File(tempDir, "dest-corrupt"))
        }
        assertTrue("Expected non-empty native error message", corruptErr.message.orEmpty().isNotBlank())

        // 3. Malformed and overflowing PAX size= must propagate IOException with non-empty C message.
        for ((label, badSize) in listOf("malformed" to "notanumber", "overflow" to "99999999999999999999999")) {
            val badPaxTar = buildTar(
                listOf(
                    TarEntry.pax(mapOf("size" to badSize)),
                    TarEntry.file("a.txt", "data".toByteArray(), mode = 0x1A4),
                ),
            )
            val badPaxArchive = writeZstFile("pax-$label.tar.zst", badPaxTar)
            val err = assertThrows(IOException::class.java) {
                NativeExtractor.extractZstdTar(badPaxArchive, File(tempDir, "dest-pax-$label"))
            }
            assertTrue("Expected non-empty C error message for $label PAX size", err.message.orEmpty().isNotBlank())
        }
        assertEquals(0, NativeExtractor.activeCallbackCount())
    }

    @Test
    fun concurrentMultiThreadedExtractionsIsolateCallbackTokens() {
        requireNativeExtractor()

        val threads = 4
        val archives = (0 until threads).map { t ->
            val entries = (0 until 150).map { i ->
                val body = "thread-$t-file-$i-".repeat(512).toByteArray()
                TarEntry.file("t$t/f_$i.txt", body, mode = 0x1A4)
            }
            writeZstFile("concurrent-$t.tar.zst", buildTar(entries))
        }

        val barrier = CyclicBarrier(threads)
        val pool = Executors.newFixedThreadPool(threads)
        try {
            val futures = (0 until threads).map { t ->
                pool.submit {
                    val dest = File(tempDir, "concurrent-dest-$t")
                    val seenProgress = AtomicInteger(0)
                    var lastRead = -1L
                    barrier.await(10, TimeUnit.SECONDS)
                    NativeExtractor.extractZstdTar(
                        archiveFile = archives[t],
                        destDir = dest,
                        workers = 2,
                        onProgress = { readBytes, totalBytes, _ ->
                            assertEquals(archives[t].length(), totalBytes)
                            assertTrue(readBytes >= lastRead)
                            lastRead = readBytes
                            seenProgress.incrementAndGet()
                        },
                    )
                    assertTrue("Thread $t expected progress callbacks", seenProgress.get() >= 1)
                    assertEquals(
                        "thread-$t-file-149-".repeat(512),
                        File(dest, "t$t/f_149.txt").readText(),
                    )
                }
            }
            for (f in futures) {
                f.get(30, TimeUnit.SECONDS)
            }
        } finally {
            pool.shutdownNow()
        }
        assertEquals(0, NativeExtractor.activeCallbackCount())
    }

    @Test
    fun extractZstdTarVerifiedReturnsAccurateStatsAndVerifiesSha256CaseInsensitively() {
        requireNativeExtractor()

        val payloadA = "verified-jni-a-".repeat(1024).toByteArray(Charsets.UTF_8)
        val payloadB = "verified-jni-b-".repeat(512).toByteArray(Charsets.UTF_8)
        val tarBytes = buildTar(
            listOf(
                TarEntry.dir("etc", mode = 0x1ED),
                TarEntry.file("etc/a.txt", payloadA, mode = 0x1A4),
                TarEntry.file("etc/b.txt", payloadB, mode = 0x1A4),
                TarEntry.dir("usr", mode = 0x1ED),
                TarEntry.file("usr/run.sh", "#!/bin/sh\necho ok\n".toByteArray(), mode = 0x1ED),
            ),
        )
        val archive = writeZstFile("verified-ok.tar.zst", tarBytes)
        val expectedSha = sha256(archive.readBytes())
        val destDir = File(tempDir, "dest-verified-ok")
        val progressEvents = CopyOnWriteArrayList<Triple<Long, Long, Long>>()

        val stats = NativeExtractor.extractZstdTarVerified(
            archiveFile = archive,
            destDir = destDir,
            expectedSha256Hex = expectedSha.uppercase(),
            workerThreads = 4,
            onProgress = { readBytes, totalBytes, entries ->
                progressEvents += Triple(readBytes, totalBytes, entries)
            },
        )

        assertEquals(expectedSha, stats.sha256Hex)
        assertEquals(archive.length(), stats.bytesRead)
        assertTrue(
            "Expected uncompressedBytes >= payload sum, got ${stats.uncompressedBytes}",
            stats.uncompressedBytes >= (payloadA.size + payloadB.size).toLong(),
        )
        assertTrue("Expected entriesExtracted >= 5, got ${stats.entriesExtracted}", stats.entriesExtracted >= 5L)
        assertTrue("Expected non-negative elapsedMs, got ${stats.elapsedMs}", stats.elapsedMs >= 0L)
        for ((read, total, entries) in progressEvents) {
            assertEquals(archive.length(), total)
            assertTrue("readBytes must be in 0..total, got $read", read in 0L..total)
            assertTrue("entries must be >= 0, got $entries", entries >= 0L)
        }
        assertArrayEquals(payloadA, File(destDir, "etc/a.txt").readBytes())
        assertArrayEquals(payloadB, File(destDir, "etc/b.txt").readBytes())
        assertTrue(File(destDir, "usr/run.sh").canExecute())
        assertEquals(0, NativeExtractor.activeCallbackCount())

        // Passing expectedSha256Hex = null still computes and returns the exact digest.
        val destUnchecked = File(tempDir, "dest-verified-null")
        val statsNull = NativeExtractor.extractZstdTarVerified(
            archiveFile = archive,
            destDir = destUnchecked,
            expectedSha256Hex = null,
            workerThreads = 2,
        )
        assertEquals(expectedSha, statsNull.sha256Hex)
        assertEquals(archive.length(), statsNull.bytesRead)
        assertEquals(0, NativeExtractor.activeCallbackCount())
    }

    @Test
    fun extractZstdTarVerifiedRejectsSha256MismatchAndInvalidHex() {
        requireNativeExtractor()

        val tarBytes = buildTar(
            listOf(
                TarEntry.file("hello.txt", "mismatch-test".toByteArray(), mode = 0x1A4),
            ),
        )
        val archive = writeZstFile("verified-mismatch.tar.zst", tarBytes)
        val actualSha = sha256(archive.readBytes())
        val wrongFirst = if (actualSha[0] == '0') '1' else '0'
        val wrongSha = wrongFirst + actualSha.substring(1)

        val mismatchErr = assertThrows(IOException::class.java) {
            NativeExtractor.extractZstdTarVerified(
                archiveFile = archive,
                destDir = File(tempDir, "dest-mismatch"),
                expectedSha256Hex = wrongSha,
                workerThreads = 2,
            )
        }
        assertTrue(
            "Expected SHA-256 mismatch message, got: ${mismatchErr.message}",
            mismatchErr.message.orEmpty().contains("SHA-256 mismatch", ignoreCase = true),
        )
        assertEquals(0, NativeExtractor.activeCallbackCount())

        // Malformed expected hex must be rejected upfront before creating/writing destination files.
        val badHexDest = File(tempDir, "dest-bad-hex")
        for (badHex in listOf("", "short", "g".repeat(64))) {
            assertThrows(IOException::class.java) {
                NativeExtractor.extractZstdTarVerified(
                    archiveFile = archive,
                    destDir = badHexDest,
                    expectedSha256Hex = badHex,
                )
            }
        }
        assertFalse(File(badHexDest, "hello.txt").exists())
        assertEquals(0, NativeExtractor.activeCallbackCount())
    }

    @Test
    fun extractZstdTarVerifiedSupportsSchema2TwoLayerSequentialExtraction() {
        requireNativeExtractor()

        // Layer 1: base OS + Node + usr-merge `lib -> usr/lib` symlink + initial read-only `opt/dsh` dir.
        val baseTar = buildTar(
            listOf(
                TarEntry.dir("etc", mode = 0x1ED),
                TarEntry.file("etc/os-release", "Ubuntu 24.04.5 LTS\n".toByteArray(), mode = 0x1A4),
                TarEntry.dir("usr", mode = 0x1ED),
                TarEntry.dir("usr/lib", mode = 0x1ED),
                TarEntry.file("usr/lib/libc.so.6", "base-libc".toByteArray(), mode = 0x1A4),
                TarEntry.symlink("lib", "usr/lib"),
                TarEntry.dir("usr/local", mode = 0x1ED),
                TarEntry.dir("usr/local/bin", mode = 0x1ED),
                TarEntry.dir("opt", mode = 0x1ED),
                TarEntry.dir("opt/node", mode = 0x1ED),
                TarEntry.dir("opt/node/bin", mode = 0x1ED),
                TarEntry.file("opt/node/bin/node", "#!/bin/sh\necho v24.22.1\n".toByteArray(), mode = 0x1ED),
                TarEntry.dir("opt/dsh", mode = 0x16D), // 0555 read-only dir to verify layer-2 overlay unlock
                TarEntry.file("opt/dsh/old.js", "base-placeholder".toByteArray(), mode = 0x1A4),
            ),
        )
        val baseArchive = writeZstFile("base-arm64-v8a.tar.zst", baseTar)
        val baseSha = sha256(baseArchive.readBytes())

        // Layer 2: engine overlay replacing files inside `opt/dsh`, adding `opt/dsh-go` & `usr/local/bin/dsh`,
        // and writing through Layer 1's `lib -> usr/lib` symlink.
        val engineTar = buildTar(
            listOf(
                TarEntry.dir("opt", mode = 0x1ED),
                TarEntry.dir("opt/dsh", mode = 0x1ED),
                TarEntry.file("opt/dsh/old.js", "replaced-by-engine-layer2".toByteArray(), mode = 0x1A4),
                TarEntry.file("opt/dsh/cli.js", "console.log('r17-engine');\n".toByteArray(), mode = 0x1A4),
                TarEntry.dir("opt/dsh-go", mode = 0x1ED),
                TarEntry.dir("opt/dsh-go/direct", mode = 0x1ED),
                TarEntry.file("opt/dsh-go/direct/preload.mjs", "// r17 preload\n".toByteArray(), mode = 0x1A4),
                TarEntry.dir("usr", mode = 0x1ED),
                TarEntry.dir("usr/local", mode = 0x1ED),
                TarEntry.dir("usr/local/bin", mode = 0x1ED),
                TarEntry.file("usr/local/bin/dsh", "#!/bin/sh\nexec /opt/node/bin/node /opt/dsh/cli.js\n".toByteArray(), mode = 0x1ED),
                TarEntry.file("lib/addon.so", "via-usr-merge-symlink".toByteArray(), mode = 0x1A4),
            ),
        )
        val engineArchive = writeZstFile("engine-arm64-v8a.tar.zst", engineTar)
        val engineSha = sha256(engineArchive.readBytes())

        val staging = File(tempDir, "schema2-jni-staging")
        val baseStats = NativeExtractor.extractZstdTarVerified(
            archiveFile = baseArchive,
            destDir = staging,
            expectedSha256Hex = baseSha,
            workerThreads = 4,
        )
        val engineStats = NativeExtractor.extractZstdTarVerified(
            archiveFile = engineArchive,
            destDir = staging,
            expectedSha256Hex = engineSha,
            workerThreads = 4,
        )

        assertEquals(baseSha, baseStats.sha256Hex)
        assertEquals(engineSha, engineStats.sha256Hex)
        assertTrue(baseStats.entriesExtracted > 0L)
        assertTrue(engineStats.entriesExtracted > 0L)

        // Base layer preserved.
        assertEquals("Ubuntu 24.04.5 LTS\n", File(staging, "etc/os-release").readText())
        assertEquals("base-libc", File(staging, "usr/lib/libc.so.6").readText())
        assertTrue(File(staging, "opt/node/bin/node").canExecute())
        assertTrue(Files.isSymbolicLink(File(staging, "lib").toPath()))
        assertEquals("usr/lib", Files.readSymbolicLink(File(staging, "lib").toPath()).toString())
        assertEquals("via-usr-merge-symlink", File(staging, "usr/lib/addon.so").readText())

        // Engine layer applied cleanly over base.
        assertEquals("replaced-by-engine-layer2", File(staging, "opt/dsh/old.js").readText())
        assertEquals("console.log('r17-engine');\n", File(staging, "opt/dsh/cli.js").readText())
        assertEquals("// r17 preload\n", File(staging, "opt/dsh-go/direct/preload.mjs").readText())
        assertTrue(File(staging, "usr/local/bin/dsh").canExecute())
        assertEquals(0, NativeExtractor.activeCallbackCount())
    }

    @Test
    fun dirfdCacheAndFreshSubtreeLayer2EnforceOverwriteSecurityAcrossRealJni() {
        requireNativeExtractor()

        val outsideDir = File(tempDir, "outside-l2").apply { mkdirs() }
        val outsideSecret = File(outsideDir, "secret.txt").apply { writeText("OUTSIDE_UNTOUCHED") }
        val staging = File(tempDir, "dirfd-l2-staging")

        // Layer 1: >70 directories (exceeds 64-entry DirFD LRU cap) + pre-existing file, symlink, and dir.
        val layer1Entries = ArrayList<TarEntry>()
        for (d in 0 until 75) {
            val dirName = "base_dirs/d_%03d".format(d)
            layer1Entries += TarEntry.dir(dirName, mode = 0x1ED)
            layer1Entries += TarEntry.file("$dirName/base.txt", "b-$d".toByteArray(), mode = 0x1A4)
        }
        layer1Entries += TarEntry.dir("shared", mode = 0x1ED)
        layer1Entries += TarEntry.file("shared/existing.txt", "old-v1".toByteArray(), mode = 0x1A4)
        layer1Entries += TarEntry.symlink("shared/escape_link", outsideSecret.absolutePath)
        layer1Entries += TarEntry.dir("shared/replace_dir", mode = 0x1ED)
        layer1Entries += TarEntry.file("shared/replace_dir/old.txt", "stale".toByteArray(), mode = 0x1A4)
        val layer1Arc = writeZstFile("dirfd-l1.tar.zst", buildTar(layer1Entries))
        val layer1Sha = sha256(layer1Arc.readBytes())

        NativeExtractor.extractZstdTarVerified(
            archiveFile = layer1Arc,
            destDir = staging,
            expectedSha256Hex = layer1Sha,
            workerThreads = 4,
        )

        // Layer 2 (non-fresh root): replace existing file/symlink/dir, create 70 brand-new subdirs (newly_created fast path),
        // re-overwrite a file in a newly_created dir, and replace a cached newly_created dir with an outside symlink.
        val layer2Entries = ArrayList<TarEntry>()
        layer2Entries += TarEntry.file("shared/existing.txt", "new-v2".toByteArray(), mode = 0x1A4)
        layer2Entries += TarEntry.file("shared/escape_link", "safe-local-file".toByteArray(), mode = 0x1A4)
        layer2Entries += TarEntry.file("shared/replace_dir", "dir-became-file".toByteArray(), mode = 0x1A4)
        layer2Entries += TarEntry.dir("fresh_l2", mode = 0x1ED)
        for (d in 0 until 70) {
            val dirName = "fresh_l2/pkg_%03d".format(d)
            layer2Entries += TarEntry.dir(dirName, mode = 0x1ED)
            layer2Entries += TarEntry.file("$dirName/a.js", "v1-$d".toByteArray(), mode = 0x1A4)
        }
        layer2Entries += TarEntry.file("fresh_l2/pkg_000/a.js", "v2-overwritten".toByteArray(), mode = 0x1A4)
        layer2Entries += TarEntry.symlink("fresh_l2/pkg_001", outsideDir.absolutePath)
        layer2Entries += TarEntry.file("fresh_l2/pkg_001/pwn.txt", "must-not-escape".toByteArray(), mode = 0x1A4)

        val layer2Arc = writeZstFile("dirfd-l2.tar.zst", buildTar(layer2Entries))
        val layer2Sha = sha256(layer2Arc.readBytes())

        val stats = NativeExtractor.extractZstdTarVerified(
            archiveFile = layer2Arc,
            destDir = staging,
            expectedSha256Hex = layer2Sha,
            workerThreads = 4,
        )
        assertEquals(layer2Sha, stats.sha256Hex)

        // Outside files must never be modified or created.
        assertEquals("OUTSIDE_UNTOUCHED", outsideSecret.readText())
        assertFalse(File(outsideDir, "pwn.txt").exists())

        // Pre-existing file, symlink, and dir replacements all succeeded safely.
        assertEquals("new-v2", File(staging, "shared/existing.txt").readText())
        assertTrue(Files.isRegularFile(File(staging, "shared/escape_link").toPath(), LinkOption.NOFOLLOW_LINKS))
        assertEquals("safe-local-file", File(staging, "shared/escape_link").readText())
        assertTrue(Files.isRegularFile(File(staging, "shared/replace_dir").toPath(), LinkOption.NOFOLLOW_LINKS))
        assertEquals("dir-became-file", File(staging, "shared/replace_dir").readText())

        // Fresh Layer-2 subtree & overwrite inside newly_created dir both succeeded.
        assertEquals("v2-overwritten", File(staging, "fresh_l2/pkg_000/a.js").readText())
        assertEquals("v1-69", File(staging, "fresh_l2/pkg_069/a.js").readText())
        assertTrue(Files.isSymbolicLink(File(staging, "fresh_l2/pkg_001").toPath()))
        assertEquals("b-74", File(staging, "base_dirs/d_074/base.txt").readText())
        assertEquals(0, NativeExtractor.activeCallbackCount())
    }

    @Test
    fun jniErrorContractsValidateStatsOutLengthMissingArchiveDestIsFileAndWorkerClamping() {
        requireNativeExtractor()

        val validTar = buildTar(
            listOf(
                TarEntry.dir("pkg", mode = 0x1ED),
                TarEntry.file("pkg/hello.txt", "clamp-ok".toByteArray(Charsets.UTF_8), mode = 0x1A4),
            ),
        )
        val archive = writeZstFile("contracts.tar.zst", validTar)
        val expectedSha = sha256(archive.readBytes())

        // 1. Direct JNI call with statsOut.size < 4 must throw IOException from feather_extract_jni.c.
        val nativeMethod = NativeExtractor::class.java.getDeclaredMethod(
            "nativeExtractZstdTar",
            String::class.java,
            String::class.java,
            String::class.java,
            Int::class.javaPrimitiveType,
            Long::class.javaPrimitiveType,
            LongArray::class.java,
        ).apply { isAccessible = true }
        val shortDest = File(tempDir, "dest-short-stats").apply { mkdirs() }
        val invEx = assertThrows(InvocationTargetException::class.java) {
            nativeMethod.invoke(
                NativeExtractor,
                archive.absolutePath,
                shortDest.absolutePath,
                null,
                2,
                0L,
                LongArray(3),
            )
        }
        assertTrue("Expected IOException cause, got ${invEx.cause}", invEx.cause is IOException)
        assertTrue(
            "Expected statsOut contract message, got ${invEx.cause?.message}",
            invEx.cause?.message.orEmpty().contains("statsOut", ignoreCase = true),
        )

        // 2. Missing archive must throw IOException cleanly without leaking callbacks.
        val missingArc = File(tempDir, "nonexistent.tar.zst")
        val missingErr = assertThrows(IOException::class.java) {
            NativeExtractor.extractZstdTarVerified(missingArc, File(tempDir, "dest-missing"))
        }
        assertTrue(missingErr.message.orEmpty().contains("does not exist", ignoreCase = true))
        assertEquals(0, NativeExtractor.activeCallbackCount())

        // 3. destDir pointing to an existing regular file must fail with IOException across JNI.
        val fileAsDest = File(tempDir, "dest-is-regular-file").apply { writeText("not-a-directory") }
        val destErr = assertThrows(IOException::class.java) {
            NativeExtractor.extractZstdTarVerified(archive, fileAsDest)
        }
        assertTrue(destErr.message.orEmpty().isNotBlank())
        assertEquals("not-a-directory", fileAsDest.readText())
        assertEquals(0, NativeExtractor.activeCallbackCount())

        // 4. Worker count clamping: negative, zero, and excessive worker counts all succeed cleanly.
        for ((idx, workers) in listOf(-8, 0, 1, 999).withIndex()) {
            val dest = File(tempDir, "dest-clamp-$idx")
            val stats = NativeExtractor.extractZstdTarVerified(
                archiveFile = archive,
                destDir = dest,
                expectedSha256Hex = expectedSha,
                workerThreads = workers,
            )
            assertEquals(expectedSha, stats.sha256Hex)
            assertEquals("clamp-ok", File(dest, "pkg/hello.txt").readText())
        }
        val legacyDest = File(tempDir, "dest-clamp-legacy")
        NativeExtractor.extractZstdTar(archiveFile = archive, destDir = legacyDest, workers = -4)
        assertEquals("clamp-ok", File(legacyDest, "pkg/hello.txt").readText())
        assertEquals(0, NativeExtractor.activeCallbackCount())
    }

    @Test
    fun cancellationCallbackThrowingExceptionPreAndMidStreamPropagatesCleanlyWithoutLeaking() {
        requireNativeExtractor()

        val payload = ByteArray(10 * 1024) { ((it * 19 + 7) and 0xFF).toByte() }
        val entries = (0 until 200).map { idx ->
            TarEntry.file("cancel_throw/f_$idx.bin", payload, mode = 0x1A4)
        }
        val archive = writeZstFile("cancel-throw.tar.zst", buildTar(entries))

        // 1. Exception thrown in isCancelled() before JNI entry.
        val preThrown = assertThrows(IllegalStateException::class.java) {
            NativeExtractor.extractZstdTarVerified(
                archiveFile = archive,
                destDir = File(tempDir, "dest-pre-throw"),
                isCancelled = { throw IllegalStateException("pre-jni cancel boom") },
            )
        }
        assertEquals("pre-jni cancel boom", preThrown.message)
        assertEquals(0, NativeExtractor.activeCallbackCount())

        // 2. Exception thrown in isCancelled() mid-stream inside real JNI dispatchProgress trampoline.
        val cancelChecks = AtomicInteger(0)
        val midThrown = assertThrows(IllegalStateException::class.java) {
            NativeExtractor.extractZstdTarVerified(
                archiveFile = archive,
                destDir = File(tempDir, "dest-mid-throw"),
                workerThreads = 4,
                isCancelled = {
                    if (cancelChecks.incrementAndGet() >= 2) {
                        throw IllegalStateException("mid-jni cancel boom")
                    }
                    false
                },
            )
        }
        assertEquals("mid-jni cancel boom", midThrown.message)
        assertTrue("Expected JNI callback invocation (checks=${cancelChecks.get()})", cancelChecks.get() >= 2)
        assertEquals(0, NativeExtractor.activeCallbackCount())

        // 3. Subsequent extraction succeeds, confirming clean JNI exception clearing.
        val healthyArchive = writeZstFile(
            "healthy-after-cancel-throw.tar.zst",
            buildTar(listOf(TarEntry.file("ok.txt", "recovered".toByteArray(), mode = 0x1A4))),
        )
        val healthyDest = File(tempDir, "dest-recovered")
        NativeExtractor.extractZstdTarVerified(healthyArchive, healthyDest)
        assertEquals("recovered", File(healthyDest, "ok.txt").readText())
        assertEquals(0, NativeExtractor.activeCallbackCount())
    }

    @Test
    fun gnuLongNameLongLinkAndHardlinkEscapeAcrossRealJni() {
        requireNativeExtractor()

        val outsideDir = File(tempDir, "outside-hl").apply { mkdirs() }
        val outsideSecret = File(outsideDir, "secret.txt").apply { writeText("TOP_SECRET_OUTSIDE") }
        val destDir = File(tempDir, "dest-gnu-hl").apply { mkdirs() }

        val longDir = "deep/" + (0 until 6).joinToString("/") { "segment_${it}_0123456789abcdef" }
        val longFilePath = "$longDir/very_long_filename_exceeding_100_bytes_limit.txt"
        val longLinkTarget = "../" + (0 until 5).joinToString("/") { "target_dir_${it}_abcdef0123456789" } + "/entry.js"
        assertTrue(longFilePath.length > 130)
        assertTrue(longLinkTarget.length > 120)

        val tarBytes = buildTar(
            listOf(
                TarEntry.gnuLongName(longFilePath),
                TarEntry.file("truncated_name", "gnu-longname-payload".toByteArray(Charsets.UTF_8), mode = 0x1A4),
                TarEntry.gnuLongLink(longLinkTarget),
                TarEntry.symlink("links/long_sym", "truncated_target"),
                // Hardlink escape attempts: traversal and symlink-mediated escape outside destDir.
                TarEntry.symlink("esc_dir", outsideDir.absolutePath),
                TarEntry.hardlink("stolen_via_traversal.txt", "../outside-hl/secret.txt", mode = 0x1A4),
                TarEntry.hardlink("stolen_via_symlink.txt", "esc_dir/secret.txt", mode = 0x1A4),
                TarEntry.file("safe/anchor.txt", "anchor-ok".toByteArray(Charsets.UTF_8), mode = 0x1A4),
            ),
        )
        val archive = writeZstFile("gnu-long-and-hl.tar.zst", tarBytes)
        val sha = sha256(archive.readBytes())

        val stats = NativeExtractor.extractZstdTarVerified(
            archiveFile = archive,
            destDir = destDir,
            expectedSha256Hex = sha,
            workerThreads = 4,
        )
        assertEquals(sha, stats.sha256Hex)

        val extractedLong = File(destDir, longFilePath)
        assertTrue("Expected GNU LongName file to exist", extractedLong.isFile)
        assertEquals("gnu-longname-payload", extractedLong.readText())

        val extractedSym = File(destDir, "links/long_sym").toPath()
        assertTrue("Expected GNU LongLink symlink to exist", Files.isSymbolicLink(extractedSym))
        assertEquals(longLinkTarget, Files.readSymbolicLink(extractedSym).toString())

        assertFalse("Traversal hardlink escape must be blocked", File(destDir, "stolen_via_traversal.txt").exists())
        assertFalse("Symlink hardlink escape must be blocked", File(destDir, "stolen_via_symlink.txt").exists())
        assertEquals("TOP_SECRET_OUTSIDE", outsideSecret.readText())
        assertEquals("anchor-ok", File(destDir, "safe/anchor.txt").readText())
        assertEquals(0, NativeExtractor.activeCallbackCount())
    }

    private fun sha256(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

    private fun writeZstFile(name: String, tarBytes: ByteArray): File =
        File(tempDir, name).apply { writeBytes(encodeZstdRawFrame(tarBytes)) }

    /** Encodes [src] as a valid RFC 8878 Zstandard frame using 128 KiB RAW blocks. */
    private fun encodeZstdRawFrame(src: ByteArray): ByteArray {
        val out = ByteArrayOutputStream(src.size + 64)
        out.write(byteArrayOf(0x28, 0xB5.toByte(), 0x2F, 0xFD.toByte(), 0x00, 0x38))
        if (src.isEmpty()) {
            out.write(byteArrayOf(0x01, 0x00, 0x00))
            return out.toByteArray()
        }
        var off = 0
        while (off < src.size) {
            val chunk = minOf(131_072, src.size - off)
            val last = if (off + chunk == src.size) 1 else 0
            val bh = (chunk shl 3) or last
            out.write(bh and 0xFF)
            out.write((bh ushr 8) and 0xFF)
            out.write((bh ushr 16) and 0xFF)
            out.write(src, off, chunk)
            off += chunk
        }
        return out.toByteArray()
    }

    private data class TarEntry(
        val name: String,
        val type: Char,
        val data: ByteArray = ByteArray(0),
        val linkTarget: String = "",
        val mode: Int = 0x1A4,
    ) {
        companion object {
            fun file(name: String, data: ByteArray, mode: Int = 0x1A4) =
                TarEntry(name = name, type = '0', data = data, mode = mode)

            fun dir(name: String, mode: Int = 0x1ED) =
                TarEntry(name = name, type = '5', mode = mode)

            fun symlink(name: String, target: String) =
                TarEntry(name = name, type = '2', linkTarget = target, mode = 0x1FF)

            fun hardlink(name: String, target: String, mode: Int = 0) =
                TarEntry(name = name, type = '1', linkTarget = target, mode = mode)

            fun gnuLongName(longPath: String) =
                TarEntry(name = "././@LongLink", type = 'L', data = longPath.toByteArray(Charsets.UTF_8) + byteArrayOf(0), mode = 0)

            fun gnuLongLink(longTarget: String) =
                TarEntry(name = "././@LongLink", type = 'K', data = longTarget.toByteArray(Charsets.UTF_8) + byteArrayOf(0), mode = 0)

            fun pax(records: Map<String, String>) =
                TarEntry(name = "PaxHeader", type = 'x', data = encodePax(records), mode = 0x1A4)

            private fun encodePax(records: Map<String, String>): ByteArray {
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

    private fun buildTar(entries: List<TarEntry>): ByteArray {
        val out = ByteArrayOutputStream()
        for (entry in entries) {
            val header = ByteArray(512)
            writeAscii(header, 0, 100, entry.name)
            writeAscii(header, 100, 8, "%07o\u0000".format(entry.mode))
            writeAscii(header, 108, 8, "0000000\u0000")
            writeAscii(header, 116, 8, "0000000\u0000")
            writeAscii(header, 124, 12, "%011o\u0000".format(entry.data.size))
            writeAscii(header, 136, 12, "00000000000\u0000")
            for (i in 148 until 156) header[i] = ' '.code.toByte()
            header[156] = entry.type.code.toByte()
            if (entry.linkTarget.isNotEmpty()) {
                writeAscii(header, 157, 100, entry.linkTarget)
            }
            writeAscii(header, 257, 6, "ustar\u0000")
            writeAscii(header, 263, 2, "00")
            var sum = 0
            for (b in header) sum += b.toInt() and 0xFF
            writeAscii(header, 148, 8, "%06o\u0000 ".format(sum))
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
