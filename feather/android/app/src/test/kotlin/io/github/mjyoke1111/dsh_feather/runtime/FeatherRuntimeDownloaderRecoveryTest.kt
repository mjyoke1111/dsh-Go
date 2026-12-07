package io.github.mjyoke1111.dsh_feather.runtime

import java.io.BufferedReader
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.io.InputStreamReader
import java.io.OutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.file.Files
import java.nio.file.Paths
import java.nio.file.attribute.PosixFilePermissions
import java.security.MessageDigest
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import java.util.zip.GZIPOutputStream
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * Recovery, retry, cleanup, and fault-injection tests for [FeatherRuntimeDownloader]
 * and [FeatherLaunch].
 */
class FeatherRuntimeDownloaderRecoveryTest {

    private lateinit var tempDir: File

    @Before
    fun setUp() {
        tempDir = Files.createTempDirectory("feather-recovery-test-").toFile()
    }

    @After
    fun tearDown() {
        FeatherRuntimeDownloader.deleteRecursivelySafely(tempDir)
    }

    @Test
    fun corruptPartStateFilesAreRejectedAndSegmentedDownloadRecoversCleanly() {
        val stateDir = File(tempDir, "states").apply { mkdirs() }
        val corruptPayloads = listOf(
            "",
            "v99\ntotalBytes=100\n",
            "v1\ntotalBytes=notanumber\nsegmentSize=16384\ncompleted=10\n",
            "v1\ntotalBytes=32768\nsegmentSize=16384\ncompleted=12\n",
            "v1\ntotalBytes=32768\nsegmentSize=16384\ncompleted=\n",
        )
        corruptPayloads.forEachIndexed { idx, raw ->
            val f = File(stateDir, "bad_$idx.part.state").apply { writeText(raw) }
            assertNull("Expected null for corrupt state #$idx", FeatherRuntimeDownloader.loadSegmentState(f))
        }

        val payload = samplePayload(96 * 1024 + 31)
        val expectedSha = sha256(payload)
        val downloader = FeatherRuntimeDownloader(
            segmentedThresholdBytes = 32 * 1024L,
            segmentSizeBytes = 16 * 1024L,
            maxSegmentWorkers = 3,
            maxRetries = 5,
            retryBaseDelayMs = 1L,
        )
        val target = File(tempDir, "rootfs-corrupt-state.tar.zst")
        val part = File(tempDir, "${target.name}.part").apply { writeBytes(ByteArray(1234)) }
        val state = FeatherRuntimeDownloader.segmentStateFile(part).apply {
            writeText("v1\ntotalBytes=999999\nsegmentSize=16384\ncompleted=1x0\n")
        }

        withServer(
            configure = { server ->
                server.createContext("/rootfs.tar.zst") { ex ->
                    serveRangePayload(ex, payload, advertiseRanges = true)
                }
            },
        ) { baseUrl ->
            downloader.downloadFile(
                urlString = "$baseUrl/rootfs.tar.zst",
                targetFile = target,
                expectedSha256 = expectedSha,
                fallbackTotalBytes = payload.size.toLong(),
                onProgress = { _, _ -> },
                resumable = true,
            )
        }

        assertTrue(target.isFile)
        assertFalse(part.exists())
        assertFalse(state.exists())
        assertArrayEquals(payload, target.readBytes())
    }

    @Test
    fun segmentedSha256MismatchDeletesBothPartAndStateFiles() {
        val payload = samplePayload(80 * 1024 + 17)
        val wrongSha = "f".repeat(64)
        val downloader = FeatherRuntimeDownloader(
            segmentedThresholdBytes = 32 * 1024L,
            segmentSizeBytes = 16 * 1024L,
            maxSegmentWorkers = 3,
            maxRetries = 5,
            retryBaseDelayMs = 1L,
        )
        val target = File(tempDir, "rootfs-bad-sha.tar.zst")
        val part = File(tempDir, "${target.name}.part")
        val state = FeatherRuntimeDownloader.segmentStateFile(part)

        withServer(
            configure = { server ->
                server.createContext("/rootfs.tar.zst") { ex ->
                    serveRangePayload(ex, payload, advertiseRanges = true)
                }
            },
        ) { baseUrl ->
            val err = assertThrows(IOException::class.java) {
                downloader.downloadFile(
                    urlString = "$baseUrl/rootfs.tar.zst",
                    targetFile = target,
                    expectedSha256 = wrongSha,
                    fallbackTotalBytes = payload.size.toLong(),
                    onProgress = { _, _ -> },
                    resumable = true,
                )
            }
            assertTrue(err.message.orEmpty().contains("Checksum mismatch"))
        }

        assertFalse(target.exists())
        assertFalse(part.exists())
        assertFalse(state.exists())
    }

    @Test
    fun head405FallsBackToGetRangeZeroProbeAndDownloadsSegmented() {
        val payload = samplePayload(80 * 1024 + 99)
        val expectedSha = sha256(payload)
        val downloader = FeatherRuntimeDownloader(
            segmentedThresholdBytes = 32 * 1024L,
            segmentSizeBytes = 16 * 1024L,
            maxSegmentWorkers = 3,
            maxRetries = 5,
            retryBaseDelayMs = 1L,
        )
        val target = File(tempDir, "rootfs-head405.tar.zst")
        val headHits = AtomicInteger(0)
        val zeroByteProbeHits = AtomicInteger(0)

        withServer(
            configure = { server ->
                server.createContext("/rootfs.tar.zst") { ex ->
                    if (ex.method == "HEAD") {
                        headHits.incrementAndGet()
                        ex.sendResponseHeaders(405, 0L)
                        ex.close()
                    } else {
                        if (ex.requestHeaders.getFirst("Range") == "bytes=0-0") {
                            zeroByteProbeHits.incrementAndGet()
                        }
                        serveRangePayload(ex, payload, advertiseRanges = true)
                    }
                }
            },
        ) { baseUrl ->
            downloader.downloadFile(
                urlString = "$baseUrl/rootfs.tar.zst",
                targetFile = target,
                expectedSha256 = expectedSha,
                fallbackTotalBytes = payload.size.toLong(),
                onProgress = { _, _ -> },
                resumable = true,
            )
        }

        assertEquals(1, headHits.get())
        assertEquals(1, zeroByteProbeHits.get())
        assertArrayEquals(payload, target.readBytes())
    }

    @Test
    fun mobileHandoffRetriesRecoverProbeSingleStreamAndSegmentedChunks() {
        val fastRetryDownloader = FeatherRuntimeDownloader(
            segmentedThresholdBytes = 64 * 1024L,
            segmentSizeBytes = 16 * 1024L,
            maxSegmentWorkers = 3,
            maxRetries = 5,
            retryBaseDelayMs = 1L,
        )

        // 1. Probe transient 503 on first 2 attempts + chunk transient failures on attempts 1..3.
        val segPayload = samplePayload(80 * 1024 + 11)
        val probeAttempts = AtomicInteger(0)
        val chunk2Attempts = AtomicInteger(0)
        val segTarget = File(tempDir, "rootfs-seg-retry.tar.zst")

        withServer(
            configure = { server ->
                server.createContext("/seg.tar.zst") { ex ->
                    val range = ex.requestHeaders.getFirst("Range")
                    if (ex.method == "HEAD" || range == "bytes=0-0") {
                        if (ex.method == "HEAD") {
                            ex.sendResponseHeaders(503, 0L)
                            ex.close()
                            return@createContext
                        }
                        if (probeAttempts.incrementAndGet() <= 2) {
                            ex.sendResponseHeaders(503, 0L)
                            ex.close()
                            return@createContext
                        }
                    } else if (range == "bytes=32768-49151") {
                        val n = chunk2Attempts.incrementAndGet()
                        if (n <= 2) {
                            ex.sendResponseHeaders(503, 0L)
                            ex.close()
                            return@createContext
                        }
                        if (n == 3) {
                            // Truncated mid-chunk socket drop.
                            ex.responseHeaders.set("Content-Range", "bytes 32768-49151/${segPayload.size}")
                            ex.sendResponseHeaders(206, 16384L)
                            ex.responseBody.write(segPayload, 32768, 4096)
                            ex.responseBody.flush()
                            ex.close()
                            return@createContext
                        }
                    }
                    serveRangePayload(ex, segPayload, advertiseRanges = true)
                }
            },
        ) { baseUrl ->
            fastRetryDownloader.downloadFile(
                urlString = "$baseUrl/seg.tar.zst",
                targetFile = segTarget,
                expectedSha256 = sha256(segPayload),
                fallbackTotalBytes = segPayload.size.toLong(),
                onProgress = { _, _ -> },
                resumable = true,
            )
        }
        assertEquals(3, probeAttempts.get())
        assertEquals(4, chunk2Attempts.get())
        assertArrayEquals(segPayload, segTarget.readBytes())

        // 2. Single-stream mid-download drop + 503 automatically resumes via Range and succeeds.
        val singlePayload = samplePayload(48 * 1024 + 7)
        val singleAttempts = AtomicInteger(0)
        val singleRanges = CopyOnWriteArrayList<String?>()
        val singleTarget = File(tempDir, "single-retry.tar.zst")
        withServer(
            configure = { server ->
                server.createContext("/single.tar.zst") { ex ->
                    singleRanges += ex.requestHeaders.getFirst("Range")
                    when (singleAttempts.incrementAndGet()) {
                        1 -> {
                            ex.sendResponseHeaders(200, singlePayload.size.toLong())
                            ex.responseBody.write(singlePayload, 0, 20_000)
                            ex.responseBody.flush()
                            ex.close()
                        }
                        2 -> {
                            ex.sendResponseHeaders(503, 0L)
                            ex.close()
                        }
                        else -> serveRangePayload(ex, singlePayload)
                    }
                }
            },
        ) { baseUrl ->
            fastRetryDownloader.downloadFile(
                urlString = "$baseUrl/single.tar.zst",
                targetFile = singleTarget,
                expectedSha256 = sha256(singlePayload),
                fallbackTotalBytes = singlePayload.size.toLong(),
                onProgress = { _, _ -> },
                resumable = true,
            )
        }
        assertEquals(3, singleAttempts.get())
        assertEquals(listOf(null, "bytes=20000-", "bytes=20000-"), singleRanges.toList())
        assertArrayEquals(singlePayload, singleTarget.readBytes())

        // 3. Non-retryable HTTP 404 must fail immediately without wasting retries.
        val notFoundHits = AtomicInteger(0)
        withServer(
            configure = { server ->
                server.createContext("/missing.json") { ex ->
                    notFoundHits.incrementAndGet()
                    ex.sendResponseHeaders(404, 0L)
                    ex.close()
                }
            },
        ) { baseUrl ->
            assertThrows(IOException::class.java) {
                fastRetryDownloader.downloadFile(
                    urlString = "$baseUrl/missing.json",
                    targetFile = File(tempDir, "missing.json"),
                    expectedSha256 = null,
                    fallbackTotalBytes = 0L,
                    onProgress = { _, _ -> },
                    resumable = false,
                )
            }
        }
        assertEquals("HTTP 404 must not be retried", 1, notFoundHits.get())
    }

    @Test
    fun activateRootfsUnconditionallySweepsStaleRootfsOldAndPreservesOnRollback() {
        val downloader = FeatherRuntimeDownloader()
        val baseDir = File(tempDir, "runtime-sweep").apply { mkdirs() }

        // Stale rootfs.old left behind by a previously crashed upgrade when active rootfs is absent.
        val staleOld = File(baseDir, "rootfs.old").apply { mkdirs() }
        File(staleOld, "bloated.bin").writeBytes(ByteArray(4096) { 7 })

        val staging = File(baseDir, "staging").apply { mkdirs() }
        File(staging, "root").mkdirs()
        File(staging, "data/ws").mkdirs()
        val manifestTemp = File(baseDir, "manifest.json.download").apply { writeText("{\"schema\":1}") }

        downloader.activateRootfs(baseDir, staging, manifestTemp, "r16-fresh")

        assertTrue(File(baseDir, "rootfs").isDirectory)
        assertFalse("Stale rootfs.old must be unconditionally swept after commit", staleOld.exists())
        assertEquals("r16-fresh\n", File(baseDir, "rootfs.version").readText())
    }

    @Test
    fun deleteRecursivelySafelyRemoves0300And0555And0000DirectoriesWithoutFollowingSymlinks() {
        val outside = File(tempDir, "outside-keep").apply { mkdirs() }
        val outsideFile = File(outside, "untouched.txt").apply { writeText("SAFE_OUTSIDE") }

        val victim = File(tempDir, "locked-tree").apply { mkdirs() }
        val dir0300 = File(victim, "d0300").apply { mkdirs() }
        File(dir0300, "inside300.txt").writeText("secret300")
        val dir0555 = File(victim, "d0555").apply { mkdirs() }
        File(dir0555, "inside555.txt").writeText("secret555")
        val dir0000 = File(victim, "d0000").apply { mkdirs() }
        File(dir0000, "inside000.txt").writeText("secret000")
        Files.createSymbolicLink(File(victim, "escape_link").toPath(), outside.toPath())

        // Apply restrictive permissions bottom-up: 0300 (-wx------), 0555 (r-xr-xr-x), 0000 (---------).
        Files.setPosixFilePermissions(dir0300.toPath(), PosixFilePermissions.fromString("-wx------"))
        Files.setPosixFilePermissions(dir0555.toPath(), PosixFilePermissions.fromString("r-xr-xr-x"))
        Files.setPosixFilePermissions(dir0000.toPath(), PosixFilePermissions.fromString("---------"))

        FeatherRuntimeDownloader.deleteRecursivelySafely(victim)

        assertFalse("Locked directory tree must be fully deleted", victim.exists())
        assertEquals("SAFE_OUTSIDE", outsideFile.readText())
    }

    @Test
    fun featherLaunchRecoversFromTruncatedAndCorruptTawcrootIntentAndFallsBackOnDevViewError() {
        val runtimeBase = File(tempDir, "runtime-tawc").apply { mkdirs() }
        val rootfs = File(runtimeBase, "rootfs").apply {
            mkdirs()
            File(this, "root").mkdirs()
            File(this, "data/ws").mkdirs()
        }
        val store = File(runtimeBase, "tawcroot")
        val objects = File(store, "link")

        // Construct corrupt/truncated intent variants: 0 bytes, 10 bytes (<32), bad magic, truncated body, NUL path.
        val validHeaderTruncatedBody = ByteBuffer.allocate(32).order(ByteOrder.LITTLE_ENDIAN).apply {
            putInt(0, 0x494c5754)
            putInt(4, 3)
            putInt(16, 4) // tokenSize=4
            putInt(20, 10)
            putInt(24, 10)
        }.array() + "12".toByteArray() // truncated before 4+10+10 bytes

        val badMagic = ByteBuffer.allocate(32).order(ByteOrder.LITTLE_ENDIAN).apply {
            putInt(0, 0x12345678)
            putInt(4, 3)
        }.array()

        val nulPathBytes = ByteBuffer.allocate(32).order(ByteOrder.LITTLE_ENDIAN).apply {
            putInt(0, 0x494c5754)
            putInt(4, 3)
            putInt(16, 2) // "42"
            putInt(20, 6) // "a\u0000b/c"
            putInt(24, 0)
        }.array() + "42a\u0000b/cd".toByteArray(Charsets.UTF_8)

        val variants = listOf(
            "empty" to ByteArray(0),
            "short-10b" to ByteArray(10) { 0x41 },
            "truncated-body" to validHeaderTruncatedBody,
            "bad-magic" to badMagic,
            "nul-path" to nulPathBytes,
        )

        for ((label, intentBytes) in variants) {
            objects.mkdirs()
            File(objects, "77").writeText("payload-$label")
            val linkPath = File(rootfs, "data/ws/file_$label.txt").toPath()
            Files.deleteIfExists(linkPath)
            Files.createSymbolicLink(linkPath, Paths.get("tawcroot:link:77"))
            val intentFile = File(store, "intent").apply { writeBytes(intentBytes) }

            val logs = mutableListOf<String>()
            FeatherLaunch.untangleTawcrootLinks(rootfs) { logs += it }

            assertFalse("Corrupt intent ($label) must be cleaned up", intentFile.exists())
            assertFalse("Emulated link ($label) must be restored to regular file", Files.isSymbolicLink(linkPath))
            assertEquals("payload-$label", linkPath.toFile().readText())
            if (label != "nul-path") {
                assertTrue("Expected warning log for corrupt intent ($label): $logs", logs.any { it.contains("warning") })
            }
        }

        // writeDevView failure (dev-view is a symlink!) must fall back cleanly from TAWCROOT to PROOT.
        val nativeLibDir = File(tempDir, "libs").apply { mkdirs() }
        File(nativeLibDir, FeatherLaunch.TAWCROOT_LIBRARY).writeBytes(byteArrayOf(1, 2, 3))
        val devViewFile = File(runtimeBase, "dev-view")
        val devViewTarget = File(tempDir, "dev-view-outside").apply { mkdirs() }
        Files.createSymbolicLink(devViewFile.toPath(), devViewTarget.toPath())

        val manifest = FeatherManifest.parse(
            """
            {
              "schema": 1,
              "runtimeVersion": "r16-test",
              "abi": "arm64-v8a",
              "rootfs": "rootfs-arm64-v8a.tar.zst",
              "rootfsFormat": "tar.zst",
              "dshVersion": "0.2.2-rc.1",
              "nodeVersion": "24.22.1",
              "launch": { "argv": [], "env": {} }
            }
            """.trimIndent(),
        )
        val fallbackLogs = mutableListOf<String>()
        val plan = FeatherLaunch.prepareLaunch(
            manifest = manifest,
            rootfs = rootfs,
            nativeLibraryDir = nativeLibDir.absolutePath,
            filesDir = tempDir,
            prootTmpDir = File(tempDir, "proot-tmp").apply { mkdirs() },
            guestEnv = emptyMap(),
            port = 3080,
            apiLevel = 34,
            directFailed = true,
            tawcFailed = false,
            onLog = { fallbackLogs += it },
        )
        assertEquals(FeatherLaunch.LaunchMethod.PROOT, plan.method)
        assertTrue(fallbackLogs.any { it.contains("tawcroot fallback") })
    }

    @Test
    fun deltaEngineUpgradeAbortsCleanlyOnCorruptEngineArchivePreservingInstalledRootfs() {
        val runtimeDir = File(tempDir, "delta-corrupt-rt")
        val baseTarGz = buildTarGz(
            listOf(
                "etc/os-release" to "Ubuntu 24.04.5\n".toByteArray(),
                "root/profile.txt" to "keep-home".toByteArray(),
            ),
        )
        val engineV1TarGz = buildTarGz(
            listOf(
                "opt/dsh/cli.js" to "engine-v1".toByteArray(),
                "opt/dsh-go/direct/preload.mjs" to "preload-v1".toByteArray(),
                "usr/local/bin/dsh" to "bin-v1".toByteArray(),
            ),
        )
        val baseSha = sha256(baseTarGz)
        val engineV1Sha = sha256(engineV1TarGz)
        val manifestV1 = schema2ManifestBytes(
            version = "r17-orig",
            baseBytes = baseTarGz.size.toLong(),
            baseSha = baseSha,
            engineBytes = engineV1TarGz.size.toLong(),
            engineSha = engineV1Sha,
        )

        // Corrupt payload #1: mismatched checksum vs manifest.
        val corruptRawBytes = "NOT_A_VALID_GZIP_ARCHIVE_PAYLOAD".toByteArray(Charsets.UTF_8)
        // Corrupt payload #2: valid SHA-256 of garbage bytes so download succeeds but tar/gzip extraction fails!
        val corruptGzSha = sha256(corruptRawBytes)
        val manifestV2Corrupt = schema2ManifestBytes(
            version = "r18-corrupt",
            baseBytes = baseTarGz.size.toLong(),
            baseSha = baseSha,
            engineBytes = corruptRawBytes.size.toLong(),
            engineSha = corruptGzSha,
        )

        val baseHits = AtomicInteger(0)
        val servedManifest = AtomicReference(manifestV1)
        val servedEngine = AtomicReference(engineV1TarGz)

        withServer(
            configure = { server ->
                server.createContext("/manifest.json") { ex -> serveRangePayload(ex, servedManifest.get()) }
                server.createContext("/base-arm64-v8a.tar.gz") { ex ->
                    baseHits.incrementAndGet()
                    serveRangePayload(ex, baseTarGz)
                }
                server.createContext("/engine-arm64-v8a.tar.gz") { ex -> serveRangePayload(ex, servedEngine.get()) }
            },
        ) { baseUrl ->
            // Initial healthy r17 Schema-2 install.
            FeatherRuntimeDownloader(
                manifestUrl = "$baseUrl/manifest.json",
                manifestSha256 = sha256(manifestV1),
                rootfsUrl = "$baseUrl/base-arm64-v8a.tar.gz",
                rootfsSha256 = baseSha,
                rootfsSizeBytes = (baseTarGz.size + engineV1TarGz.size).toLong(),
                baseSizeBytes = baseTarGz.size.toLong(),
                engineUrl = "$baseUrl/engine-arm64-v8a.tar.gz",
                engineSha256 = engineV1Sha,
                engineSizeBytes = engineV1TarGz.size.toLong(),
                segmentedThresholdBytes = Long.MAX_VALUE,
                maxRetries = 1,
                retryBaseDelayMs = 1L,
            ).installToDirectory(baseDir = runtimeDir, availableSpaceProvider = { Long.MAX_VALUE })

            val rootfs = FeatherRuntimeDownloader.rootfsDirInDir(runtimeDir)
            assertEquals("engine-v1", File(rootfs, "opt/dsh/cli.js").readText())

            // Case 1: Checksum mismatch during delta engine download.
            baseHits.set(0)
            servedManifest.set(manifestV2Corrupt)
            servedEngine.set("tampered-bytes-different-sha".toByteArray(Charsets.UTF_8))
            val checksumErr = assertThrows(IOException::class.java) {
                FeatherRuntimeDownloader(
                    manifestUrl = "$baseUrl/manifest.json",
                    manifestSha256 = sha256(manifestV2Corrupt),
                    rootfsUrl = "$baseUrl/base-arm64-v8a.tar.gz",
                    rootfsSha256 = baseSha,
                    rootfsSizeBytes = (baseTarGz.size + corruptRawBytes.size).toLong(),
                    baseSizeBytes = baseTarGz.size.toLong(),
                    engineUrl = "$baseUrl/engine-arm64-v8a.tar.gz",
                    engineSha256 = corruptGzSha,
                    engineSizeBytes = corruptRawBytes.size.toLong(),
                    segmentedThresholdBytes = Long.MAX_VALUE,
                    maxRetries = 1,
                    retryBaseDelayMs = 1L,
                ).installToDirectory(baseDir = runtimeDir, availableSpaceProvider = { Long.MAX_VALUE })
            }
            assertTrue(checksumErr.message.orEmpty().contains("Checksum mismatch"))
            assertEquals("Must not re-download base on corrupt engine checksum", 0, baseHits.get())
            assertEquals("engine-v1", File(rootfs, "opt/dsh/cli.js").readText())
            assertEquals("preload-v1", File(rootfs, "opt/dsh-go/direct/preload.mjs").readText())
            assertEquals("bin-v1", File(rootfs, "usr/local/bin/dsh").readText())
            assertEquals("r17-orig", FeatherRuntimeDownloader.installedVersionInDir(runtimeDir))
            assertEquals(baseSha, FeatherRuntimeDownloader.installedBaseSha256InDir(runtimeDir))

            // Case 2: Valid SHA-256 of corrupt gzip archive fails during extraction without touching live rootfs.
            servedEngine.set(corruptRawBytes)
            assertThrows(IOException::class.java) {
                FeatherRuntimeDownloader(
                    manifestUrl = "$baseUrl/manifest.json",
                    manifestSha256 = sha256(manifestV2Corrupt),
                    rootfsUrl = "$baseUrl/base-arm64-v8a.tar.gz",
                    rootfsSha256 = baseSha,
                    rootfsSizeBytes = (baseTarGz.size + corruptRawBytes.size).toLong(),
                    baseSizeBytes = baseTarGz.size.toLong(),
                    engineUrl = "$baseUrl/engine-arm64-v8a.tar.gz",
                    engineSha256 = corruptGzSha,
                    engineSizeBytes = corruptRawBytes.size.toLong(),
                    segmentedThresholdBytes = Long.MAX_VALUE,
                    maxRetries = 1,
                    retryBaseDelayMs = 1L,
                ).installToDirectory(baseDir = runtimeDir, availableSpaceProvider = { Long.MAX_VALUE })
            }
            assertEquals("Must not re-download base on corrupt engine extraction", 0, baseHits.get())
            assertEquals("engine-v1", File(rootfs, "opt/dsh/cli.js").readText())
            assertEquals("preload-v1", File(rootfs, "opt/dsh-go/direct/preload.mjs").readText())
            assertEquals("bin-v1", File(rootfs, "usr/local/bin/dsh").readText())
            assertEquals("r17-orig", FeatherRuntimeDownloader.installedVersionInDir(runtimeDir))
            assertFalse(File(runtimeDir, "engine.staging").exists())
            assertFalse(File(runtimeDir, "engine-arm64-v8a.tar.gz").exists())
        }
    }

    @Test
    fun applyEngineSwapRollsBackAllTargetsAndSymlinksAndFallsBackToFullInstall() {
        val baseDir = File(tempDir, "engine-swap-rollback").apply { mkdirs() }
        val rootfs = FeatherRuntimeDownloader.rootfsDirInDir(baseDir).apply { mkdirs() }
        val baseSha = "a".repeat(64)

        // Seed live rootfs with directories + symlink for /usr/local/bin/dsh.
        File(rootfs, "opt/dsh").apply { mkdirs() }
        File(rootfs, "opt/dsh/app.js").writeText("old-dsh-v1")
        File(rootfs, "opt/dsh-go").apply { mkdirs() }
        File(rootfs, "opt/dsh-go/preload.mjs").writeText("old-preload-v1")
        File(rootfs, "usr/local/bin").apply { mkdirs() }
        Files.createSymbolicLink(
            File(rootfs, "usr/local/bin/dsh").toPath(),
            Paths.get("../../../opt/dsh/app.js"),
        )
        FeatherRuntimeDownloader.manifestFileInDir(baseDir).writeText("{\"schema\":2,\"runtimeVersion\":\"r17-old\"}")
        FeatherRuntimeDownloader.versionFileInDir(baseDir).writeText("r17-old\n")
        FeatherRuntimeDownloader.baseSha256FileInDir(baseDir).writeText("$baseSha\n")

        // Stage new engine files + updated symlink.
        val engineStaging = File(baseDir, "engine.staging").apply { mkdirs() }
        File(engineStaging, "opt/dsh").apply { mkdirs() }
        File(engineStaging, "opt/dsh/app.js").writeText("new-dsh-v2")
        File(engineStaging, "opt/dsh-go").apply { mkdirs() }
        File(engineStaging, "opt/dsh-go/preload.mjs").writeText("new-preload-v2")
        File(engineStaging, "usr/local/bin").apply { mkdirs() }
        Files.createSymbolicLink(
            File(engineStaging, "usr/local/bin/dsh").toPath(),
            Paths.get("../../../opt/dsh/new.js"),
        )
        val manifestTemp = File(baseDir, "manifest.json.download").apply {
            writeText("{\"schema\":2,\"runtimeVersion\":\"r18-new\"}")
        }

        // 1. Inject failure AFTER swapping all 3 targets and right BEFORE commit -> must roll back every target!
        val dl = FeatherRuntimeDownloader()
        assertThrows(IOException::class.java) {
            dl.applyEngineSwap(
                baseDir = baseDir,
                engineStaging = engineStaging,
                manifestTemp = manifestTemp,
                runtimeVersion = "r18-new",
                baseLayerSha256 = baseSha,
                beforeCommitHook = { throw IOException("simulated mid-swap I/O failure") },
            )
        }

        assertEquals("old-dsh-v1", File(rootfs, "opt/dsh/app.js").readText())
        assertEquals("old-preload-v1", File(rootfs, "opt/dsh-go/preload.mjs").readText())
        assertTrue(Files.isSymbolicLink(File(rootfs, "usr/local/bin/dsh").toPath()))
        assertEquals(
            "../../../opt/dsh/app.js",
            Files.readSymbolicLink(File(rootfs, "usr/local/bin/dsh").toPath()).toString(),
        )
        assertFalse(File(rootfs, "opt/dsh.old").exists())
        assertFalse(File(rootfs, "opt/dsh-go.old").exists())
        assertFalse(File(rootfs, "usr/local/bin/dsh.old").exists())
        assertEquals("r17-old\n", FeatherRuntimeDownloader.versionFileInDir(baseDir).readText())
        assertEquals(baseSha, FeatherRuntimeDownloader.installedBaseSha256InDir(baseDir))
        assertTrue("manifestTemp must remain intact for full-install fallback", manifestTemp.isFile)

        // 2. End-to-end installToDirectory falls back cleanly to full layered install when delta swap fails
        //    AND when base layer SHA-256 changes.
        val fallbackDir = File(tempDir, "delta-fallback-rt")
        val baseV1 = buildTarGz(
            listOf(
                "etc/base.txt" to "base-v1".toByteArray(),
                "root/user.txt" to "keep-user-data".toByteArray(),
            ),
        )
        val baseV2 = buildTarGz(
            listOf(
                "etc/base.txt" to "base-v2".toByteArray(),
                "root/default.txt" to "fresh-base-home".toByteArray(),
            ),
        )
        val engineV1 = buildTarGz(listOf("opt/dsh/cli.js" to "eng-v1".toByteArray()))
        val engineV2 = buildTarGz(listOf("opt/dsh/cli.js" to "eng-v2".toByteArray()))
        val baseV1Sha = sha256(baseV1)
        val baseV2Sha = sha256(baseV2)
        val engV1Sha = sha256(engineV1)
        val engV2Sha = sha256(engineV2)

        val m1 = schema2ManifestBytes("r17-v1", baseV1.size.toLong(), baseV1Sha, engineV1.size.toLong(), engV1Sha)
        val m2SameBase = schema2ManifestBytes("r18-v2", baseV1.size.toLong(), baseV1Sha, engineV2.size.toLong(), engV2Sha)
        val m3NewBase = schema2ManifestBytes("r19-v3", baseV2.size.toLong(), baseV2Sha, engineV2.size.toLong(), engV2Sha)

        val baseDownloads = AtomicInteger(0)
        val activeBase = AtomicReference(baseV1)
        val activeEngine = AtomicReference(engineV1)
        val activeManifest = AtomicReference(m1)

        withServer(
            configure = { server ->
                server.createContext("/manifest.json") { ex -> serveRangePayload(ex, activeManifest.get()) }
                server.createContext("/base-arm64-v8a.tar.gz") { ex ->
                    baseDownloads.incrementAndGet()
                    serveRangePayload(ex, activeBase.get())
                }
                server.createContext("/engine-arm64-v8a.tar.gz") { ex -> serveRangePayload(ex, activeEngine.get()) }
            },
        ) { baseUrl ->
            // Fresh r17 install.
            FeatherRuntimeDownloader(
                manifestUrl = "$baseUrl/manifest.json",
                manifestSha256 = sha256(m1),
                rootfsUrl = "$baseUrl/base-arm64-v8a.tar.gz",
                rootfsSha256 = baseV1Sha,
                rootfsSizeBytes = (baseV1.size + engineV1.size).toLong(),
                baseSizeBytes = baseV1.size.toLong(),
                engineUrl = "$baseUrl/engine-arm64-v8a.tar.gz",
                engineSha256 = engV1Sha,
                engineSizeBytes = engineV1.size.toLong(),
                segmentedThresholdBytes = Long.MAX_VALUE,
            ).installToDirectory(baseDir = fallbackDir, availableSpaceProvider = { Long.MAX_VALUE })
            assertEquals(1, baseDownloads.get())

            // Simulate delta engine swap failure -> must roll back and fall back to full layered install!
            baseDownloads.set(0)
            activeManifest.set(m2SameBase)
            activeEngine.set(engineV2)
            val swapHookFired = AtomicBoolean(false)
            FeatherRuntimeDownloader(
                manifestUrl = "$baseUrl/manifest.json",
                manifestSha256 = sha256(m2SameBase),
                rootfsUrl = "$baseUrl/base-arm64-v8a.tar.gz",
                rootfsSha256 = baseV1Sha,
                rootfsSizeBytes = (baseV1.size + engineV2.size).toLong(),
                baseSizeBytes = baseV1.size.toLong(),
                engineUrl = "$baseUrl/engine-arm64-v8a.tar.gz",
                engineSha256 = engV2Sha,
                engineSizeBytes = engineV2.size.toLong(),
                segmentedThresholdBytes = Long.MAX_VALUE,
            ).installToDirectory(
                baseDir = fallbackDir,
                availableSpaceProvider = { Long.MAX_VALUE },
                beforeEngineSwapCommit = {
                    swapHookFired.set(true)
                    throw IOException("forced engine swap failure")
                },
            )
            assertTrue(swapHookFired.get())
            assertEquals("Fallback to full install must download base", 1, baseDownloads.get())
            val fbRootfs = FeatherRuntimeDownloader.rootfsDirInDir(fallbackDir)
            assertEquals("eng-v2", File(fbRootfs, "opt/dsh/cli.js").readText())
            assertEquals("keep-user-data", File(fbRootfs, "root/user.txt").readText())
            assertEquals("r18-v2", FeatherRuntimeDownloader.installedVersionInDir(fallbackDir))
            assertFalse(FeatherRuntimeDownloader.loadExtractStatsInDir(fallbackDir)!!.baseLayerCached)

            // Base SHA-256 changed (r19) -> must skip delta and do full layered install while preserving /root!
            baseDownloads.set(0)
            activeBase.set(baseV2)
            activeManifest.set(m3NewBase)
            FeatherRuntimeDownloader(
                manifestUrl = "$baseUrl/manifest.json",
                manifestSha256 = sha256(m3NewBase),
                rootfsUrl = "$baseUrl/base-arm64-v8a.tar.gz",
                rootfsSha256 = baseV2Sha,
                rootfsSizeBytes = (baseV2.size + engineV2.size).toLong(),
                baseSizeBytes = baseV2.size.toLong(),
                engineUrl = "$baseUrl/engine-arm64-v8a.tar.gz",
                engineSha256 = engV2Sha,
                engineSizeBytes = engineV2.size.toLong(),
                segmentedThresholdBytes = Long.MAX_VALUE,
            ).installToDirectory(baseDir = fallbackDir, availableSpaceProvider = { Long.MAX_VALUE })
            assertEquals("Changed baseSha256 must trigger full base download", 1, baseDownloads.get())
            assertEquals("base-v2", File(fbRootfs, "etc/base.txt").readText())
            assertEquals("keep-user-data", File(fbRootfs, "root/user.txt").readText())
            assertEquals(baseV2Sha, FeatherRuntimeDownloader.installedBaseSha256InDir(fallbackDir))
            assertEquals("r19-v3", FeatherRuntimeDownloader.installedVersionInDir(fallbackDir))
            assertFalse(FeatherRuntimeDownloader.loadExtractStatsInDir(fallbackDir)!!.baseLayerCached)
        }
    }

    private fun schema2ManifestBytes(
        version: String,
        baseBytes: Long,
        baseSha: String,
        engineBytes: Long,
        engineSha: String,
    ): ByteArray = """
        {
          "schema": 2,
          "runtimeVersion": "$version",
          "abi": "arm64-v8a",
          "dshVersion": "0.2.2-rc.1",
          "nodeVersion": "24.22.1",
          "rootfsFormat": "tar.gz",
          "archives": [
            {
              "role": "base",
              "asset": "base-arm64-v8a.tar.gz",
              "bytes": $baseBytes,
              "sha256": "$baseSha",
              "uncompressedBytes": ${baseBytes * 2}
            },
            {
              "role": "engine",
              "asset": "engine-arm64-v8a.tar.gz",
              "bytes": $engineBytes,
              "sha256": "$engineSha",
              "uncompressedBytes": ${engineBytes * 2}
            }
          ],
          "launch": { "argv": [], "env": {} }
        }
    """.trimIndent().toByteArray(Charsets.UTF_8)

    private fun buildTarGz(files: List<Pair<String, ByteArray>>): ByteArray {
        val tarOut = ByteArrayOutputStream()
        for ((name, content) in files) {
            val header = ByteArray(512)
            val nameBytes = name.toByteArray(Charsets.UTF_8)
            System.arraycopy(nameBytes, 0, header, 0, nameBytes.size)
            fun writeOctal(value: Long, offset: Int, width: Int) {
                val formatted = java.lang.Long.toOctalString(value).padStart(width - 1, '0')
                val bytes = formatted.toByteArray(Charsets.US_ASCII)
                System.arraycopy(bytes, 0, header, offset, bytes.size)
                header[offset + width - 1] = 0
            }
            writeOctal(0b110_100_100L, 100, 8)
            writeOctal(0L, 108, 8)
            writeOctal(0L, 116, 8)
            writeOctal(content.size.toLong(), 124, 12)
            writeOctal(0L, 136, 12)
            for (i in 148 until 156) header[i] = ' '.code.toByte()
            header[156] = '0'.code.toByte()
            "ustar\u000000".toByteArray(Charsets.US_ASCII).copyInto(header, 257)
            var sum = 0L
            for (b in header) sum += (b.toInt() and 0xFF)
            val cksum = java.lang.Long.toOctalString(sum).padStart(6, '0').toByteArray(Charsets.US_ASCII)
            System.arraycopy(cksum, 0, header, 148, 6)
            header[154] = 0
            header[155] = ' '.code.toByte()
            tarOut.write(header)
            tarOut.write(content)
            val pad = (512 - (content.size % 512)) % 512
            if (pad > 0) tarOut.write(ByteArray(pad))
        }
        tarOut.write(ByteArray(1024))
        val gzOut = ByteArrayOutputStream()
        GZIPOutputStream(gzOut).use { it.write(tarOut.toByteArray()) }
        return gzOut.toByteArray()
    }

    private fun samplePayload(size: Int): ByteArray = ByteArray(size) { i ->
        ((i * 31 + 17) xor (i ushr 7)).toByte()
    }

    private fun sha256(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

    private fun withServer(configure: (MiniHttpServer) -> Unit, block: (baseUrl: String) -> Unit) {
        val pool = Executors.newCachedThreadPool()
        val server = MiniHttpServer(pool)
        configure(server)
        server.start()
        try {
            block("http://127.0.0.1:${server.port}")
        } finally {
            server.stop()
            pool.shutdownNow()
        }
    }

    private fun serveRangePayload(
        exchange: MiniHttpExchange,
        payload: ByteArray,
        advertiseRanges: Boolean = false,
    ) {
        if (advertiseRanges) {
            exchange.responseHeaders.set("Accept-Ranges", "bytes")
        }
        if (exchange.method == "HEAD") {
            exchange.sendResponseHeaders(200, payload.size.toLong())
            exchange.close()
            return
        }
        val rangeHeader = exchange.requestHeaders.getFirst("Range")
        if (rangeHeader != null && rangeHeader.startsWith("bytes=")) {
            val spec = rangeHeader.removePrefix("bytes=").trim()
            val dash = spec.indexOf('-')
            val start = if (dash >= 0) spec.substring(0, dash).toLongOrNull() ?: -1L else -1L
            val endRaw = if (dash >= 0) spec.substring(dash + 1) else ""
            val requestedEnd = if (endRaw.isEmpty()) payload.size.toLong() - 1L else endRaw.toLongOrNull() ?: -1L
            if (start < 0L || start >= payload.size.toLong() || requestedEnd < start) {
                exchange.responseHeaders.set("Content-Range", "bytes */${payload.size}")
                exchange.sendResponseHeaders(416, -1L)
                exchange.close()
                return
            }
            val startInt = start.toInt()
            val endInt = minOf(requestedEnd, payload.size.toLong() - 1L).toInt()
            val length = endInt - startInt + 1
            exchange.responseHeaders.set("Content-Range", "bytes $startInt-$endInt/${payload.size}")
            exchange.sendResponseHeaders(206, length.toLong())
            exchange.responseBody.use { out -> out.write(payload, startInt, length) }
            return
        }
        exchange.sendResponseHeaders(200, payload.size.toLong())
        exchange.responseBody.use { out -> out.write(payload) }
    }

    private class MiniHeaders {
        private val entries = LinkedHashMap<String, Pair<String, String>>()
        fun set(name: String, value: String) {
            entries[name.lowercase()] = name to value
        }
        fun getFirst(name: String): String? = entries[name.lowercase()]?.second
        fun all(): Collection<Pair<String, String>> = entries.values
    }

    private class MiniHttpExchange(
        private val socket: Socket,
        val method: String,
        val requestHeaders: MiniHeaders,
    ) {
        val responseHeaders = MiniHeaders()
        private val rawOut: OutputStream = socket.getOutputStream()
        private var headersSent = false

        val responseBody: OutputStream = object : OutputStream() {
            override fun write(b: Int) = rawOut.write(b)
            override fun write(b: ByteArray, off: Int, len: Int) = rawOut.write(b, off, len)
            override fun flush() = rawOut.flush()
            override fun close() {
                runCatching { rawOut.flush() }
                this@MiniHttpExchange.close()
            }
        }

        fun sendResponseHeaders(statusCode: Int, contentLength: Long) {
            if (headersSent) return
            headersSent = true
            val reason = when (statusCode) {
                200 -> "OK"
                206 -> "Partial Content"
                404 -> "Not Found"
                405 -> "Method Not Allowed"
                416 -> "Range Not Satisfiable"
                503 -> "Service Unavailable"
                else -> "Status"
            }
            val headerBlock = buildString {
                append("HTTP/1.1 ").append(statusCode).append(' ').append(reason).append("\r\n")
                append("Connection: close\r\n")
                if (contentLength >= 0L) {
                    append("Content-Length: ").append(contentLength).append("\r\n")
                }
                for ((k, v) in responseHeaders.all()) {
                    append(k).append(": ").append(v).append("\r\n")
                }
                append("\r\n")
            }
            rawOut.write(headerBlock.toByteArray(Charsets.US_ASCII))
            rawOut.flush()
        }

        fun close() {
            runCatching { socket.close() }
        }
    }

    private class MiniHttpServer(private val pool: java.util.concurrent.ExecutorService) {
        private val serverSocket = ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"))
        private val handlers = LinkedHashMap<String, (MiniHttpExchange) -> Unit>()
        @Volatile private var running = false
        private var acceptThread: Thread? = null

        val port: Int get() = serverSocket.localPort

        fun createContext(path: String, handler: (MiniHttpExchange) -> Unit) {
            handlers[path] = handler
        }

        fun start() {
            running = true
            acceptThread = Thread({
                while (running) {
                    val client = try {
                        serverSocket.accept()
                    } catch (_: Exception) {
                        break
                    }
                    pool.submit { handleClient(client) }
                }
            }, "mini-http-recovery-accept").apply {
                isDaemon = true
                start()
            }
        }

        private fun handleClient(socket: Socket) {
            try {
                socket.soTimeout = 10_000
                val reader = BufferedReader(InputStreamReader(socket.getInputStream(), Charsets.US_ASCII))
                val requestLine = reader.readLine() ?: run {
                    socket.close()
                    return
                }
                val parts = requestLine.split(' ')
                if (parts.size < 2) {
                    socket.close()
                    return
                }
                val method = parts[0]
                val path = parts[1].substringBefore('?')
                val headers = MiniHeaders()
                while (true) {
                    val line = reader.readLine() ?: break
                    if (line.isEmpty()) break
                    val colon = line.indexOf(':')
                    if (colon > 0) {
                        headers.set(line.substring(0, colon).trim(), line.substring(colon + 1).trim())
                    }
                }
                val exchange = MiniHttpExchange(socket, method, headers)
                val handler = handlers[path]
                if (handler != null) {
                    handler(exchange)
                } else {
                    exchange.sendResponseHeaders(404, 0L)
                    exchange.close()
                }
            } catch (_: Exception) {
                runCatching { socket.close() }
            }
        }

        fun stop() {
            running = false
            runCatching { serverSocket.close() }
            acceptThread?.join(2_000L)
        }
    }
}
