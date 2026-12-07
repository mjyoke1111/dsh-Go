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
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.Paths
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.zip.GZIPOutputStream
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * v3.1.0 runtime hardening & optimization unit tests covering:
 * - Throttled segmented download `.state` atomic disk persistence (1500ms interval + forced flush on cancel/error/last chunk)
 * - `http.maxConnections` Keep-Alive pool sizing when `<= 5`
 * - [FeatherRuntimeController.diagnostics] 5s TTL rootfs walk cache & invalidation on clear/install/uninstall
 * - [FeatherRuntimeController] `broadcastStatus()` main-looper coalescing via `AtomicBoolean` without lost wakeups
 * - `.old` engine-swap crash recovery (orphaned `opt/dsh.old`, orphaned `rootfs.old`, and atomic mid-swap rollback)
 */
class V31RuntimeHardeningTest {

    private lateinit var tempDir: File
    private val controllersToClose = mutableListOf<FeatherRuntimeController>()

    @Before
    fun setUp() {
        tempDir = Files.createTempDirectory("feather-v31-hardening-").toFile()
    }

    @After
    fun tearDown() {
        for (ctrl in controllersToClose) {
            ctrl.closeForTest()
        }
        controllersToClose.clear()
        FeatherRuntimeDownloader.deleteRecursivelySafely(tempDir)
    }

    @Test
    fun segmentedDownloadThrottlesStatePersistenceAndFlushesOnCompletionAndCancel() {
        val payload = samplePayload(12 * 16 * 1024 + 137) // 13 chunks at 16 KiB each
        val expectedSha = sha256(payload)

        // 1. Frozen clock: 13 chunks complete inside <1500ms -> only initial persist + final chunk persist (2 writes!).
        val frozenClock = AtomicLong(10_000L)
        val fastPersists = CopyOnWriteArrayList<Int>()
        val fastDownloader = FeatherRuntimeDownloader(
            segmentedThresholdBytes = 32 * 1024L,
            segmentSizeBytes = 16 * 1024L,
            maxSegmentWorkers = 3,
            maxRetries = 3,
            retryBaseDelayMs = 1L,
            statePersistIntervalMs = 1_500L,
            monotonicClockMs = { frozenClock.get() },
            onSegmentStatePersisted = { bits -> fastPersists += bits.count { it } },
        )
        val targetFast = File(tempDir, "throttled-fast.tar.zst")

        withServer(
            configure = { server ->
                server.createContext("/payload.tar.zst") { ex ->
                    serveRangePayload(ex, payload)
                }
            },
        ) { baseUrl ->
            fastDownloader.downloadFile(
                urlString = "$baseUrl/payload.tar.zst",
                targetFile = targetFast,
                expectedSha256 = expectedSha,
                fallbackTotalBytes = payload.size.toLong(),
                onProgress = { _, _ -> },
                resumable = true,
            )
        }

        assertTrue(targetFast.isFile)
        assertArrayEquals(payload, targetFast.readBytes())
        assertEquals("Expected exactly initial (0) + final (13) persists under 1500ms", 2, fastPersists.size)
        assertEquals(0, fastPersists.first())
        assertEquals(13, fastPersists.last())

        // 2. Advancing clock (+600ms per chunk, 2 workers): persists every >=1500ms (~every 3rd chunk) + last.
        val stepClock = AtomicLong(20_000L)
        val timedPersists = CopyOnWriteArrayList<Int>()
        val timedDownloader = FeatherRuntimeDownloader(
            segmentedThresholdBytes = 32 * 1024L,
            segmentSizeBytes = 16 * 1024L,
            maxSegmentWorkers = 2,
            maxRetries = 3,
            retryBaseDelayMs = 1L,
            statePersistIntervalMs = 1_500L,
            monotonicClockMs = { stepClock.get() },
            onSegmentStatePersisted = { bits -> timedPersists += bits.count { it } },
        )
        val targetTimed = File(tempDir, "throttled-timed.tar.zst")

        withServer(
            configure = { server ->
                server.createContext("/payload-timed.tar.zst") { ex ->
                    if (ex.method == "GET") {
                        stepClock.addAndGet(600L)
                    }
                    serveRangePayload(ex, payload)
                }
            },
        ) { baseUrl ->
            timedDownloader.downloadFile(
                urlString = "$baseUrl/payload-timed.tar.zst",
                targetFile = targetTimed,
                expectedSha256 = expectedSha,
                fallbackTotalBytes = payload.size.toLong(),
                onProgress = { _, _ -> },
                resumable = true,
            )
        }

        assertArrayEquals(payload, targetTimed.readBytes())
        assertTrue(
            "Expected throttled periodic persists (3..8), got ${timedPersists.size}: $timedPersists",
            timedPersists.size in 3..8,
        )
        assertEquals(13, timedPersists.last())
        for (i in 1 until timedPersists.size) {
            assertTrue("Persisted chunk counts must be monotonic", timedPersists[i] >= timedPersists[i - 1])
        }

        // 3. Mid-download cancellation with frozen clock MUST still flush dirty completed chunks in finally!
        val cancelFlag = AtomicBoolean(false)
        val servedChunks = AtomicInteger(0)
        val cancelPersists = CopyOnWriteArrayList<Int>()
        val cancelDownloader = FeatherRuntimeDownloader(
            segmentedThresholdBytes = 32 * 1024L,
            segmentSizeBytes = 16 * 1024L,
            maxSegmentWorkers = 2,
            maxRetries = 1,
            retryBaseDelayMs = 1L,
            statePersistIntervalMs = 60_000L,
            monotonicClockMs = { 50_000L },
            onSegmentStatePersisted = { bits -> cancelPersists += bits.count { it } },
        )
        val targetCancel = File(tempDir, "throttled-cancel.tar.zst")
        val partCancel = File(tempDir, "${targetCancel.name}.part")
        val stateCancel = FeatherRuntimeDownloader.segmentStateFile(partCancel)

        withServer(
            configure = { server ->
                server.createContext("/payload-cancel.tar.zst") { ex ->
                    if (ex.method == "GET") {
                        val n = servedChunks.incrementAndGet()
                        if (n >= 5) {
                            Thread.sleep(60)
                            cancelFlag.set(true)
                        }
                    }
                    serveRangePayload(ex, payload)
                }
            },
        ) { baseUrl ->
            assertThrows(IOException::class.java) {
                cancelDownloader.downloadFile(
                    urlString = "$baseUrl/payload-cancel.tar.zst",
                    targetFile = targetCancel,
                    expectedSha256 = expectedSha,
                    fallbackTotalBytes = payload.size.toLong(),
                    onProgress = { _, _ -> },
                    isCancelled = { cancelFlag.get() },
                    resumable = true,
                )
            }
        }

        val savedState = FeatherRuntimeDownloader.loadSegmentState(stateCancel)
        assertNotNull("Dirty segment state must be flushed on cancellation", savedState)
        val completedCount = savedState!!.completed.count { it }
        assertTrue("Expected >= 2 completed chunks persisted on cancel, got $completedCount", completedCount >= 2)
        assertTrue("Expected final flush persist to record >= 2 chunks, got $cancelPersists", cancelPersists.last() >= 2)
    }

    @Test
    fun httpMaxConnectionsRaisesDefaultWhenAtMostFiveAndPreservesHigherCustomValue() {
        val propKey = "http.maxConnections"
        val prev = System.getProperty(propKey)
        try {
            System.clearProperty(propKey)
            FeatherRuntimeDownloader.ensureHttpKeepAlivePoolCapacity()
            assertEquals("8", System.getProperty(propKey))

            System.setProperty(propKey, "5")
            FeatherRuntimeDownloader.ensureHttpKeepAlivePoolCapacity()
            assertEquals("8", System.getProperty(propKey))

            System.setProperty(propKey, "12")
            FeatherRuntimeDownloader.ensureHttpKeepAlivePoolCapacity()
            assertEquals("12", System.getProperty(propKey))
        } finally {
            if (prev == null) {
                System.clearProperty(propKey)
            } else {
                System.setProperty(propKey, prev)
            }
        }
    }

    @Test
    fun diagnosticsCachesRootfsWalkWithinTtlAndInvalidatesOnExpiryClearAndUninstall() {
        val runtimeDir = File(tempDir, "rt-ttl")
        seedInstalledRuntime(runtimeDir, version = "r17-ttl")
        val rootfs = FeatherRuntimeDownloader.rootfsDirInDir(runtimeDir)
        val cacheDir = File(rootfs, "root/.cache/node-compile-cache").apply { mkdirs() }
        File(cacheDir, "mod-a.bin").writeBytes(ByteArray(1024) { 7 })

        val clockMs = AtomicLong(10_000L)
        val walkCount = AtomicInteger(0)
        val controller = createController(
            runtimeDir = runtimeDir,
            elapsedRealtimeMs = { clockMs.get() },
            rootfsStatsWalker = { dir ->
                walkCount.incrementAndGet()
                FeatherRuntimeController.computeRootfsAndCompileCacheStats(dir)
            },
        )

        val d1 = controller.diagnostics()
        assertEquals(1, walkCount.get())
        assertEquals(1024L, d1["compileCacheBytes"])
        assertEquals(1, d1["compileCacheFiles"])

        // Within 5s TTL -> must reuse cached walk stats without walking rootfs again.
        clockMs.set(14_999L)
        val d2 = controller.diagnostics()
        assertEquals(1, walkCount.get())
        assertEquals(1024L, d2["compileCacheBytes"])

        // At TTL boundary (5000ms elapsed) -> cache expires and re-walks rootfs.
        clockMs.set(15_000L)
        val d3 = controller.diagnostics()
        assertEquals(2, walkCount.get())
        assertEquals(1024L, d3["compileCacheBytes"])

        // clearCompileCache() immediately invalidates diagnostics cache even within TTL.
        clockMs.set(15_100L)
        val freed = controller.clearCompileCache()
        assertEquals(1024L, freed)
        val d4 = controller.diagnostics()
        assertEquals(3, walkCount.get())
        assertEquals(0L, d4["compileCacheBytes"])
        assertEquals(0, d4["compileCacheFiles"])

        // uninstall() invalidates diagnostics cache and returns zero rootfs bytes.
        val uninstallLatch = CountDownLatch(1)
        controller.uninstall { uninstallLatch.countDown() }
        assertTrue(uninstallLatch.await(5, TimeUnit.SECONDS))
        clockMs.set(15_200L)
        val d5 = controller.diagnostics()
        assertEquals(0L, d5["rootfsBytes"])
        assertEquals(0L, d5["compileCacheBytes"])
    }

    @Test
    fun broadcastStatusCoalescesRapidProgressTicksWithoutLosingFinalSnapshot() {
        val runtimeDir = File(tempDir, "rt-coalesce")
        val mainQueue = ConcurrentLinkedQueue<() -> Unit>()
        val postedCount = AtomicInteger(0)
        val installBurstDone = CountDownLatch(1)
        val allowFinish = CountDownLatch(1)
        val secondBurstDone = CountDownLatch(1)
        val manifest = FeatherManifest.parse(schema2ManifestJson("r17-coalesce"))

        val controller = createController(
            runtimeDir = runtimeDir,
            mainPoster = { action ->
                postedCount.incrementAndGet()
                mainQueue.add(action)
            },
            installRunner = { onDl, _, _, _ ->
                // Emit 50 rapid download progress ticks before main looper drains a single frame.
                for (mb in 1L..50L) {
                    onDl(mb * 1024L * 1024L, 100L * 1024L * 1024L)
                }
                installBurstDone.countDown()
                allowFinish.await(5, TimeUnit.SECONDS)
                // After main looper drained, emit one more tick to prove no lost wakeup!
                onDl(80L * 1024L * 1024L, 100L * 1024L * 1024L)
                secondBurstDone.countDown()
                manifest
            },
        )

        val received = CopyOnWriteArrayList<Map<String, Any?>>()
        controller.addStatusListener { snap -> received += snap }

        controller.installAndStart()
        assertTrue(installBurstDone.await(5, TimeUnit.SECONDS))

        // 1 initial DOWNLOADING broadcast + 50 progress ticks MUST coalesce into 1 pending main-looper post!
        assertEquals("Expected 51 status updates to coalesce into 1 queued post", 1, postedCount.get())
        assertEquals(1, mainQueue.size)

        // Drain queued main-looper post -> listener receives latest 50 MB snapshot.
        mainQueue.poll()?.invoke()
        assertEquals(1, received.size)
        assertEquals(50L * 1024L * 1024L, received.last()["downloadedBytes"])

        // Unblock second burst after draining -> must schedule a fresh post (no lost wakeup).
        allowFinish.countDown()
        assertTrue(secondBurstDone.await(5, TimeUnit.SECONDS))
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5)
        while (mainQueue.isEmpty() && System.nanoTime() < deadline) {
            Thread.sleep(5)
        }
        assertTrue("Expected follow-up post after drain", postedCount.get() >= 2)
        while (true) {
            val next = mainQueue.poll() ?: break
            next.invoke()
        }
        assertTrue("Expected listener to receive post-drain updates", received.size >= 2)
    }

    @Test
    fun diagnosticsCacheGenPreventsStaleWalkFromOverwritingInvalidation() {
        val runtimeDir = File(tempDir, "rt-toctou")
        seedInstalledRuntime(runtimeDir, version = "r17-toctou")
        val rootfs = FeatherRuntimeDownloader.rootfsDirInDir(runtimeDir)
        val cacheDir = File(rootfs, "root/.cache/node-compile-cache").apply { mkdirs() }
        File(cacheDir, "stale.bin").writeBytes(ByteArray(2048) { 9 })

        val walkStarted = CountDownLatch(1)
        val allowWalkFinish = CountDownLatch(1)
        val walkCount = AtomicInteger(0)
        val controller = createController(
            runtimeDir = runtimeDir,
            elapsedRealtimeMs = { 10_000L },
            rootfsStatsWalker = { dir ->
                val callNo = walkCount.incrementAndGet()
                val stats = FeatherRuntimeController.computeRootfsAndCompileCacheStats(dir)
                if (callNo == 1) {
                    walkStarted.countDown()
                    allowWalkFinish.await(5, TimeUnit.SECONDS)
                }
                stats
            },
        )

        val bg = Executors.newSingleThreadExecutor()
        try {
            val staleFuture = bg.submit(java.util.concurrent.Callable { controller.diagnostics() })
            assertTrue("Expected first walk to begin", walkStarted.await(5, TimeUnit.SECONDS))

            // Invalidate cache while the first rootfs walk is still in flight.
            val freed = controller.clearCompileCache()
            assertEquals(2048L, freed)

            allowWalkFinish.countDown()
            val staleResult = staleFuture.get(5, TimeUnit.SECONDS)
            assertEquals(2048L, staleResult["compileCacheBytes"])

            // Because diagnosticsCacheGen advanced during the walk, the stale walk
            // MUST NOT have populated the cache; next diagnostics() must re-walk and see 0 bytes!
            val freshResult = controller.diagnostics()
            assertEquals(2, walkCount.get())
            assertEquals(0L, freshResult["compileCacheBytes"])
            assertEquals(0, freshResult["compileCacheFiles"])
        } finally {
            bg.shutdownNow()
        }
    }

    @Test
    fun broadcastStatusPreservesDistinctPhaseTransitionsWithoutCoalescingAcrossPhases() {
        val runtimeDir = File(tempDir, "rt-phase-transitions")
        val mainQueue = ConcurrentLinkedQueue<() -> Unit>()
        val installDone = CountDownLatch(1)
        val startEntered = CountDownLatch(1)
        val manifest = FeatherManifest.parse(schema2ManifestJson("r17-phases"))

        val controller = FeatherRuntimeController(
            runtimeDir = runtimeDir,
            prootTmpDir = File(tempDir, "proot-tmp-phases"),
            nativeLibraryDir = File(tempDir, "native-libs").absolutePath,
            apiLevel = 34,
            totalMemoryBytes = 8L * PerformanceRules.GIB,
            lowRamDevice = false,
            failureStore = InMemoryFailureStore(),
            foregroundController = NoopForegroundController(),
            syncWakeLock = {},
            refreshResolvConf = {},
            mainPoster = { action -> mainQueue.add(action) },
            elapsedRealtimeMs = { 10_000L },
            installRunner = { onDl, onExt, _, _ ->
                // Rapid ticks within DOWNLOADING should coalesce into 1 DOWNLOADING entry,
                // and rapid ticks within EXTRACTING should coalesce into 1 EXTRACTING entry.
                onDl(1024L, 4096L)
                onDl(2048L, 4096L)
                onDl(4096L, 4096L)
                onExt(1024L, 4096L)
                onExt(4096L, 4096L)
                seedInstalledRuntime(runtimeDir, version = "r17-phases")
                installDone.countDown()
                manifest
            },
            processFactory = { _, _, _, _, _ ->
                object : FeatherRuntimeController.ManagedProcess {
                    override val launchMethod: FeatherLaunch.LaunchMethod? = FeatherLaunch.LaunchMethod.DIRECT
                    override val startupError: String? = null
                    override fun start(callerEnv: Map<String, String>, directFailed: Boolean, tawcFailed: Boolean) {
                        startEntered.countDown()
                    }
                    override fun stop(expected: Boolean) {}
                    override fun awaitExit(timeoutMs: Long): Boolean = true
                }
            },
            methodSelector = { _, _, _, _, _, _ -> FeatherLaunch.LaunchMethod.DIRECT },
            nativeExtractorAvailable = { true },
            nativeLoadErrorProvider = { null },
            loadInitialStateAsync = false,
        )
        controllersToClose += controller

        val phases = CopyOnWriteArrayList<String>()
        controller.addStatusListener { snap ->
            phases += (snap["phase"] as String)
        }

        // Do NOT drain mainQueue until install -> INSTALLED -> STARTING have all fired!
        controller.installAndStart()
        assertTrue(installDone.await(5, TimeUnit.SECONDS))
        assertTrue(startEntered.await(5, TimeUnit.SECONDS))

        while (true) {
            val next = mainQueue.poll() ?: break
            next.invoke()
        }

        // Must preserve DOWNLOADING -> EXTRACTING -> INSTALLED -> STARTING without dropping intermediate phases!
        assertTrue(
            "Expected DOWNLOADING, EXTRACTING, INSTALLED, STARTING in order, got $phases",
            phases.size >= 4 &&
                phases[0] == FeatherRuntimeController.RuntimePhase.DOWNLOADING.wire &&
                phases[1] == FeatherRuntimeController.RuntimePhase.EXTRACTING.wire &&
                phases[2] == FeatherRuntimeController.RuntimePhase.INSTALLED.wire &&
                phases[3] == FeatherRuntimeController.RuntimePhase.STARTING.wire,
        )
    }

    @Test
    fun orphanedDotOldSwapBackupsForceFullInstallAndCleanRetiredRootfsOld() {
        val baseDir = File(tempDir, "rt-dot-old-recovery").apply { mkdirs() }
        val baseTarGz = buildTarGz(
            listOf(
                "etc/os-release" to "Ubuntu 24.04.5 LTS\n",
                "opt/node/bin/node" to "#!/bin/sh\necho node24\n",
            ),
        )
        val engineTarGz = buildTarGz(
            listOf(
                "opt/dsh/cli.js" to "engine-v2-clean",
                "opt/dsh-go/direct/preload.mjs" to "preload-v2-clean",
                "usr/local/bin/dsh" to "#!/bin/sh\necho v2\n",
            ),
        )
        val baseSha = sha256(baseTarGz)
        val engineSha = sha256(engineTarGz)
        val manifestBytes = schema2ManifestJson(
            version = "r18-recovered",
            baseSha = baseSha,
            engineSha = engineSha,
            baseAsset = "base-arm64-v8a.tar.gz",
            engineAsset = "engine-arm64-v8a.tar.gz",
            baseSize = baseTarGz.size.toLong(),
            engineSize = engineTarGz.size.toLong(),
        ).toByteArray(Charsets.UTF_8)
        val parsedV2 = FeatherManifest.parse(String(manifestBytes, Charsets.UTF_8))

        // Seed an installed r17 rootfs whose previous engine swap crashed mid-move:
        // `opt/dsh.old` exists while live `opt/dsh` is missing, plus a stale `rootfs.old` directory!
        seedInstalledRuntime(baseDir, version = "r17-crashed", baseSha = baseSha, engineSha = "c".repeat(64))
        val rootfs = FeatherRuntimeDownloader.rootfsDirInDir(baseDir)
        val liveDsh = File(rootfs, "opt/dsh")
        val orphanBackup = File(rootfs, "opt/dsh.old")
        assertTrue(liveDsh.renameTo(orphanBackup))
        assertFalse(liveDsh.exists())
        assertTrue(orphanBackup.isDirectory)

        val staleRetiredRootfs = File(baseDir, "rootfs.old").apply { mkdirs() }
        File(staleRetiredRootfs, "stale.txt").writeText("leftover-from-crash")

        val downloader = FeatherRuntimeDownloader()
        assertFalse(
            "Orphaned opt/dsh.old without live opt/dsh must disable delta upgrade and force full install",
            downloader.canUseDeltaEngineUpgrade(baseDir, parsedV2),
        )

        val baseHits = AtomicInteger(0)
        val engineHits = AtomicInteger(0)
        withServer(
            configure = { server ->
                server.createContext("/manifest.json") { ex -> serveRangePayload(ex, manifestBytes) }
                server.createContext("/base-arm64-v8a.tar.gz") { ex ->
                    if (ex.method == "GET") baseHits.incrementAndGet()
                    serveRangePayload(ex, baseTarGz)
                }
                server.createContext("/engine-arm64-v8a.tar.gz") { ex ->
                    if (ex.method == "GET") engineHits.incrementAndGet()
                    serveRangePayload(ex, engineTarGz)
                }
            },
        ) { baseUrl ->
            val installed = FeatherRuntimeDownloader(
                manifestUrl = "$baseUrl/manifest.json",
                manifestSha256 = sha256(manifestBytes),
                rootfsUrl = "$baseUrl/base-arm64-v8a.tar.gz",
                rootfsSha256 = baseSha,
                rootfsSizeBytes = (baseTarGz.size + engineTarGz.size).toLong(),
                baseSizeBytes = baseTarGz.size.toLong(),
                engineUrl = "$baseUrl/engine-arm64-v8a.tar.gz",
                engineSha256 = engineSha,
                engineSizeBytes = engineTarGz.size.toLong(),
                segmentedThresholdBytes = Long.MAX_VALUE,
                maxRetries = 1,
                retryBaseDelayMs = 1L,
            ).installToDirectory(
                baseDir = baseDir,
                availableSpaceProvider = { Long.MAX_VALUE },
            )
            assertEquals("r18-recovered", installed.runtimeVersion)
        }

        assertTrue("Full recovery install must download base layer", baseHits.get() >= 1)
        assertTrue("Full recovery install must download engine layer", engineHits.get() >= 1)
        assertFalse("Stale rootfs.old must be cleaned up", staleRetiredRootfs.exists())
        assertFalse("Orphaned opt/dsh.old must not remain in recovered rootfs", File(rootfs, "opt/dsh.old").exists())
        assertEquals("engine-v2-clean", File(rootfs, "opt/dsh/cli.js").readText())
        assertEquals("preload-v2-clean", File(rootfs, "opt/dsh-go/direct/preload.mjs").readText())
        assertEquals("r18-recovered", FeatherRuntimeDownloader.installedVersionInDir(baseDir))

        // Verify mid-swap failure in applyEngineSwap rolls back live files & symlinks and cleans all .old backups.
        val engineStaging = File(baseDir, "engine.staging").apply { mkdirs() }
        File(engineStaging, "opt/dsh").apply { mkdirs() }
        File(engineStaging, "opt/dsh/cli.js").writeText("broken-v3")
        File(engineStaging, "opt/dsh-go/direct").apply { mkdirs() }
        File(engineStaging, "opt/dsh-go/direct/preload.mjs").writeText("broken-preload-v3")
        File(engineStaging, "usr/local/bin").apply { mkdirs() }
        Files.createSymbolicLink(File(engineStaging, "usr/local/bin/dsh").toPath(), Paths.get("../../../opt/dsh/cli.js"))
        val manifestTmp = File(baseDir, "manifest.json.download").apply {
            writeText("{\"schema\":2,\"runtimeVersion\":\"r19-broken\"}")
        }

        assertThrows(IOException::class.java) {
            downloader.applyEngineSwap(
                baseDir = baseDir,
                engineStaging = engineStaging,
                manifestTemp = manifestTmp,
                runtimeVersion = "r19-broken",
                baseLayerSha256 = baseSha,
                beforeCommitHook = { throw IOException("power-loss before commit") },
            )
        }

        assertEquals("engine-v2-clean", File(rootfs, "opt/dsh/cli.js").readText())
        assertEquals("preload-v2-clean", File(rootfs, "opt/dsh-go/direct/preload.mjs").readText())
        assertEquals("r18-recovered", FeatherRuntimeDownloader.installedVersionInDir(baseDir))
        assertFalse(Files.exists(File(rootfs, "opt/dsh.old").toPath(), LinkOption.NOFOLLOW_LINKS))
        assertFalse(Files.exists(File(rootfs, "opt/dsh-go.old").toPath(), LinkOption.NOFOLLOW_LINKS))
        assertFalse(Files.exists(File(rootfs, "usr/local/bin/dsh.old").toPath(), LinkOption.NOFOLLOW_LINKS))
    }

    private class InMemoryFailureStore : FeatherRuntimeController.FailureStore {
        private val map = ConcurrentHashMap<String, String>()
        override fun getString(key: String): String? = map[key]
        override fun putStrings(entries: Map<String, String>) {
            map.putAll(entries)
        }
        override fun remove(vararg keys: String) {
            for (k in keys) map.remove(k)
        }
    }

    private class NoopForegroundController : FeatherRuntimeController.ForegroundController {
        override fun startForegroundEngine(statusText: String) {}
        override fun stopForegroundEngine() {}
        override fun updateNotification(statusText: String?) {}
    }

    private fun createController(
        runtimeDir: File,
        mainPoster: (() -> Unit) -> Unit = { action -> action() },
        elapsedRealtimeMs: () -> Long = { System.nanoTime() / 1_000_000L },
        installRunner: (
            (Long, Long) -> Unit,
            (Long, Long) -> Unit,
            (String) -> Unit,
            () -> Boolean,
        ) -> FeatherManifest = { _, _, _, _ -> throw AssertionError("unexpected install") },
        rootfsStatsWalker: (File) -> FeatherRuntimeController.Companion.RootfsDirectoryStats = { dir ->
            FeatherRuntimeController.computeRootfsAndCompileCacheStats(dir)
        },
    ): FeatherRuntimeController {
        val ctrl = FeatherRuntimeController(
            runtimeDir = runtimeDir,
            prootTmpDir = File(tempDir, "proot-tmp-${runtimeDir.name}"),
            nativeLibraryDir = File(tempDir, "native-libs").absolutePath,
            apiLevel = 34,
            totalMemoryBytes = 8L * PerformanceRules.GIB,
            lowRamDevice = false,
            failureStore = InMemoryFailureStore(),
            foregroundController = NoopForegroundController(),
            syncWakeLock = {},
            refreshResolvConf = {},
            mainPoster = mainPoster,
            elapsedRealtimeMs = elapsedRealtimeMs,
            installRunner = installRunner,
            processFactory = { _, _, _, _, _ ->
                object : FeatherRuntimeController.ManagedProcess {
                    override val launchMethod: FeatherLaunch.LaunchMethod? = FeatherLaunch.LaunchMethod.DIRECT
                    override val startupError: String? = null
                    override fun start(callerEnv: Map<String, String>, directFailed: Boolean, tawcFailed: Boolean) {}
                    override fun stop(expected: Boolean) {}
                    override fun awaitExit(timeoutMs: Long): Boolean = true
                }
            },
            methodSelector = { _, _, _, _, _, _ -> FeatherLaunch.LaunchMethod.DIRECT },
            nativeExtractorAvailable = { true },
            nativeLoadErrorProvider = { null },
            loadInitialStateAsync = false,
            rootfsStatsWalker = rootfsStatsWalker,
        )
        controllersToClose += ctrl
        return ctrl
    }

    private fun schema2ManifestJson(
        version: String,
        baseSha: String = "a".repeat(64),
        engineSha: String = "b".repeat(64),
        baseAsset: String = "base-arm64-v8a.tar.zst",
        engineAsset: String = "engine-arm64-v8a.tar.zst",
        baseSize: Long = 100_000L,
        engineSize: Long = 50_000L,
    ): String {
        val fmt = when {
            baseAsset.endsWith(".tar.gz", ignoreCase = true) -> "tar.gz"
            baseAsset.endsWith(".tar.xz", ignoreCase = true) -> "tar.xz"
            else -> "tar.zst"
        }
        return """
        {
          "schema": 2,
          "runtimeVersion": "$version",
          "abi": "arm64-v8a",
          "dshVersion": "0.2.2-rc.1",
          "nodeVersion": "24.22.1",
          "rootfsFormat": "$fmt",
          "archives": [
            {
              "role": "base",
              "asset": "$baseAsset",
              "bytes": $baseSize,
              "sha256": "$baseSha",
              "uncompressedBytes": ${baseSize * 2}
            },
            {
              "role": "engine",
              "asset": "$engineAsset",
              "bytes": $engineSize,
              "sha256": "$engineSha",
              "uncompressedBytes": ${engineSize * 2}
            }
          ],
          "launch": { "argv": [], "env": {} }
        }
    """.trimIndent()
    }

    private fun seedInstalledRuntime(
        runtimeDir: File,
        version: String,
        baseSha: String = "a".repeat(64),
        engineSha: String = "b".repeat(64),
    ) {
        runtimeDir.mkdirs()
        val rootfs = FeatherRuntimeDownloader.rootfsDirInDir(runtimeDir).apply { mkdirs() }
        File(rootfs, "opt/dsh").apply { mkdirs() }
        File(rootfs, "opt/dsh/cli.js").writeText("v1-cli")
        File(rootfs, "opt/dsh-go/direct").apply { mkdirs() }
        File(rootfs, "opt/dsh-go/direct/preload.mjs").writeText("v1-preload")
        File(rootfs, "usr/local/bin").apply { mkdirs() }
        File(rootfs, "usr/local/bin/dsh").writeText("#!/bin/sh\necho v1\n")
        FeatherRuntimeDownloader.manifestFileInDir(runtimeDir)
            .writeText(schema2ManifestJson(version, baseSha, engineSha), Charsets.UTF_8)
        FeatherRuntimeDownloader.versionFileInDir(runtimeDir).writeText("$version\n", Charsets.UTF_8)
        FeatherRuntimeDownloader.baseSha256FileInDir(runtimeDir).writeText("$baseSha\n", Charsets.UTF_8)
    }

    private fun samplePayload(size: Int): ByteArray =
        ByteArray(size) { i -> ((i * 31 + 17) and 0xFF).toByte() }

    private fun sha256(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

    private fun buildTarGz(files: List<Pair<String, String>>): ByteArray {
        val tarOut = ByteArrayOutputStream()
        for ((name, content) in files) {
            val data = content.toByteArray(Charsets.UTF_8)
            val hdr = ByteArray(512)
            val nameBytes = name.toByteArray(Charsets.UTF_8)
            System.arraycopy(nameBytes, 0, hdr, 0, minOf(nameBytes.size, 100))
            writeAscii(hdr, 100, "0000755\u0000")
            writeAscii(hdr, 108, "0000000\u0000")
            writeAscii(hdr, 116, "0000000\u0000")
            writeAscii(hdr, 124, "%011o\u0000".format(data.size))
            writeAscii(hdr, 136, "00000000000\u0000")
            for (i in 148 until 156) hdr[i] = ' '.code.toByte()
            hdr[156] = '0'.code.toByte()
            writeAscii(hdr, 257, "ustar\u0000")
            writeAscii(hdr, 263, "00")
            var sum = 0
            for (b in hdr) sum += b.toInt() and 0xFF
            writeAscii(hdr, 148, "%06o\u0000 ".format(sum))
            tarOut.write(hdr)
            tarOut.write(data)
            val rem = data.size % 512
            if (rem != 0) tarOut.write(ByteArray(512 - rem))
        }
        tarOut.write(ByteArray(1024))
        val gzOut = ByteArrayOutputStream()
        GZIPOutputStream(gzOut).use { it.write(tarOut.toByteArray()) }
        return gzOut.toByteArray()
    }

    private fun writeAscii(dest: ByteArray, off: Int, text: String) {
        val bytes = text.toByteArray(Charsets.US_ASCII)
        System.arraycopy(bytes, 0, dest, off, bytes.size)
    }

    private fun withServer(
        configure: (MiniHttpServer) -> Unit,
        block: (baseUrl: String) -> Unit,
    ) {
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

    private fun serveRangePayload(exchange: MiniHttpExchange, payload: ByteArray) {
        exchange.responseHeaders.set("Accept-Ranges", "bytes")
        exchange.responseHeaders.set("ETag", "\"v31-test-etag\"")
        if (exchange.method == "HEAD") {
            exchange.sendResponseHeaders(200, payload.size.toLong())
            exchange.close()
            return
        }
        val range = exchange.requestHeaders.getFirst("Range")
        if (range != null && range.startsWith("bytes=")) {
            val spec = range.removePrefix("bytes=").trim()
            val parts = spec.split('-', limit = 2)
            val start = parts[0].toLongOrNull() ?: 0L
            val end = parts.getOrNull(1)?.toLongOrNull() ?: (payload.size - 1).toLong()
            if (start < 0L || start >= payload.size) {
                exchange.sendResponseHeaders(416, 0L)
                exchange.close()
                return
            }
            val startInt = start.toInt()
            val endInt = minOf(end, (payload.size - 1).toLong()).toInt()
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
                416 -> "Range Not Satisfiable"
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
            }, "mini-http-v31-accept").apply {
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
