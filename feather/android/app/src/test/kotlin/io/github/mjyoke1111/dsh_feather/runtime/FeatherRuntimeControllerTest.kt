package io.github.mjyoke1111.dsh_feather.runtime

import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * Pure-JVM unit tests for [FeatherRuntimeController] covering:
 * - Synchronous `direct` -> `tawcroot` -> `proot` fallback on launch `IOException` (`EACCES`)
 * - Asynchronous pre-ready exit (`126`) fallback chain & post-ready crash non-blacklisting
 * - Concurrent `uninstall()` vs `installAndStart()` `operationGen` race safety
 * - `diagnostics()` Schema-2 & fused native extraction telemetry (`extract-stats.json` + `nativeLoadError`)
 */
class FeatherRuntimeControllerTest {

    private lateinit var tempDir: File
    private val controllersToClose = mutableListOf<FeatherRuntimeController>()

    @Before
    fun setUp() {
        tempDir = Files.createTempDirectory("feather-ctrl-test-").toFile()
    }

    @After
    fun tearDown() {
        for (ctrl in controllersToClose) {
            ctrl.closeForTest()
        }
        controllersToClose.clear()
        FeatherRuntimeDownloader.deleteRecursivelySafely(tempDir)
    }

    private class InMemoryFailureStore : FeatherRuntimeController.FailureStore {
        private val map = ConcurrentHashMap<String, String>()

        override fun getString(key: String): String? = map[key]

        override fun putStrings(entries: Map<String, String>) {
            map.putAll(entries)
        }

        override fun remove(vararg keys: String) {
            for (k in keys) {
                map.remove(k)
            }
        }
    }

    private class RecordingForegroundController : FeatherRuntimeController.ForegroundController {
        val starts = CopyOnWriteArrayList<String>()
        val stops = AtomicInteger(0)
        val notifications = CopyOnWriteArrayList<String>()

        override fun startForegroundEngine(statusText: String) {
            starts += statusText
        }

        override fun stopForegroundEngine() {
            stops.incrementAndGet()
        }

        override fun updateNotification(statusText: String?) {
            notifications += statusText ?: "<default>"
        }
    }

    private class FakeManagedProcess(
        private val onStart: (
            self: FakeManagedProcess,
            callerEnv: Map<String, String>,
            directFailed: Boolean,
            tawcFailed: Boolean,
        ) -> Unit,
    ) : FeatherRuntimeController.ManagedProcess {
        @Volatile override var launchMethod: FeatherLaunch.LaunchMethod? = null
        @Volatile override var startupError: String? = null
        val stopped = AtomicBoolean(false)

        override fun start(callerEnv: Map<String, String>, directFailed: Boolean, tawcFailed: Boolean) {
            onStart(this, callerEnv, directFailed, tawcFailed)
        }

        override fun stop(expected: Boolean) {
            stopped.set(true)
        }

        override fun awaitExit(timeoutMs: Long): Boolean = true
    }

    private fun schema2ManifestJson(
        version: String = "r17-test-schema2",
        baseSha: String = "a".repeat(64),
        engineSha: String = "b".repeat(64),
    ): String = """
        {
          "schema": 2,
          "runtimeVersion": "$version",
          "abi": "arm64-v8a",
          "dshVersion": "0.2.2-rc.1",
          "nodeVersion": "24.22.1",
          "rootfsFormat": "tar.zst",
          "archives": [
            {
              "role": "base",
              "asset": "base-arm64-v8a.tar.zst",
              "bytes": 110000000,
              "sha256": "$baseSha",
              "uncompressedBytes": 420000000
            },
            {
              "role": "engine",
              "asset": "engine-arm64-v8a.tar.zst",
              "bytes": 40000000,
              "sha256": "$engineSha",
              "uncompressedBytes": 160000000
            }
          ],
          "launch": { "argv": [], "env": {} }
        }
    """.trimIndent()

    private fun seedInstalledRuntime(
        runtimeDir: File,
        version: String = "r17-test-schema2",
        baseSha: String = "a".repeat(64),
        engineSha: String = "b".repeat(64),
    ): FeatherManifest {
        runtimeDir.mkdirs()
        val rootfs = FeatherRuntimeDownloader.rootfsDirInDir(runtimeDir).apply { mkdirs() }
        File(rootfs, "opt/dsh").apply { mkdirs() }
        File(rootfs, "opt/dsh/index.js").writeText("console.log('ok');\n")
        val manifestText = schema2ManifestJson(version, baseSha, engineSha)
        FeatherRuntimeDownloader.manifestFileInDir(runtimeDir).writeText(manifestText, Charsets.UTF_8)
        FeatherRuntimeDownloader.versionFileInDir(runtimeDir).writeText("$version\n", Charsets.UTF_8)
        FeatherRuntimeDownloader.baseSha256FileInDir(runtimeDir).writeText("$baseSha\n", Charsets.UTF_8)
        return FeatherManifest.parse(manifestText)
    }

    private fun createController(
        runtimeDir: File,
        failureStore: FeatherRuntimeController.FailureStore = InMemoryFailureStore(),
        foregroundController: FeatherRuntimeController.ForegroundController = RecordingForegroundController(),
        installRunner: (
            onDownloadProgress: (Long, Long) -> Unit,
            onExtractProgress: (Long, Long) -> Unit,
            onLog: (String) -> Unit,
            isCancelled: () -> Boolean,
        ) -> FeatherManifest = { _, _, _, _ -> throw AssertionError("installRunner should not be invoked") },
        processFactory: (
            manifest: FeatherManifest,
            rootfs: File,
            totalMemoryBytes: Long?,
            lowRamDevice: Boolean,
            listener: FeatherRuntimeController.ProcessListener,
        ) -> FeatherRuntimeController.ManagedProcess = { _, _, _, _, _ ->
            throw AssertionError("processFactory should not be invoked")
        },
        methodSelector: (
            rootfs: File,
            abi: String,
            nativeLibraryDir: String,
            apiLevel: Int,
            directFailed: Boolean,
            tawcFailed: Boolean,
        ) -> FeatherLaunch.LaunchMethod = { _, _, _, _, directFailed, tawcFailed ->
            when {
                !directFailed -> FeatherLaunch.LaunchMethod.DIRECT
                !tawcFailed -> FeatherLaunch.LaunchMethod.TAWCROOT
                else -> FeatherLaunch.LaunchMethod.PROOT
            }
        },
        nativeExtractorAvailable: () -> Boolean = { true },
        nativeLoadErrorProvider: () -> String? = { null },
    ): FeatherRuntimeController {
        val ctrl = FeatherRuntimeController(
            runtimeDir = runtimeDir,
            prootTmpDir = File(tempDir, "proot-tmp"),
            nativeLibraryDir = File(tempDir, "native-libs").absolutePath,
            apiLevel = 34,
            totalMemoryBytes = 8L * PerformanceRules.GIB,
            lowRamDevice = false,
            failureStore = failureStore,
            foregroundController = foregroundController,
            syncWakeLock = {},
            refreshResolvConf = {},
            mainPoster = { action -> action() },
            elapsedRealtimeMs = { System.nanoTime() / 1_000_000L },
            installRunner = installRunner,
            processFactory = processFactory,
            methodSelector = methodSelector,
            nativeExtractorAvailable = nativeExtractorAvailable,
            nativeLoadErrorProvider = nativeLoadErrorProvider,
            loadInitialStateAsync = false,
        )
        controllersToClose += ctrl
        return ctrl
    }

    @Test
    fun synchronousDirectIoExceptionFallsBackToTawcrootThenProot() {
        val runtimeDir = File(tempDir, "rt-sync-fallback")
        val version = "r17-sync-fallback"
        seedInstalledRuntime(runtimeDir, version = version)
        val failureStore = InMemoryFailureStore()
        val attempts = CopyOnWriteArrayList<FeatherLaunch.LaunchMethod>()
        val runningLatch = CountDownLatch(1)
        val readyExecutor = Executors.newSingleThreadExecutor()

        try {
            val controller = createController(
                runtimeDir = runtimeDir,
                failureStore = failureStore,
                processFactory = { _, _, _, _, listener ->
                    FakeManagedProcess { self, _, directFailed, tawcFailed ->
                        when {
                            !directFailed -> {
                                self.launchMethod = FeatherLaunch.LaunchMethod.DIRECT
                                attempts += FeatherLaunch.LaunchMethod.DIRECT
                                throw IOException("Cannot run program: error=13, Permission denied (EACCES)")
                            }
                            !tawcFailed -> {
                                self.launchMethod = FeatherLaunch.LaunchMethod.TAWCROOT
                                attempts += FeatherLaunch.LaunchMethod.TAWCROOT
                                throw IOException("tawcroot execve EACCES")
                            }
                            else -> {
                                self.launchMethod = FeatherLaunch.LaunchMethod.PROOT
                                attempts += FeatherLaunch.LaunchMethod.PROOT
                                readyExecutor.execute {
                                    listener.onReady(self, "http://127.0.0.1:3080", "proot_ready_tok")
                                }
                            }
                        }
                    }
                },
            )
            controller.addStatusListener { snap ->
                if (snap["phase"] == "running") {
                    runningLatch.countDown()
                }
            }

            assertTrue(controller.start())
            assertTrue("Timed out waiting for proot fallback RUNNING state", runningLatch.await(5, TimeUnit.SECONDS))

            assertEquals(
                listOf(
                    FeatherLaunch.LaunchMethod.DIRECT,
                    FeatherLaunch.LaunchMethod.TAWCROOT,
                    FeatherLaunch.LaunchMethod.PROOT,
                ),
                attempts.toList(),
            )
            val snap = controller.status()
            assertEquals("running", snap["phase"])
            assertEquals("proot", snap["launchMethod"])
            assertEquals("http://127.0.0.1:3080", snap["baseUrl"])
            assertEquals("proot_ready_tok", snap["token"])
            assertEquals(version, failureStore.getString(FeatherRuntimeController.KEY_DIRECT_FAILED_VERSION))
            assertEquals(version, failureStore.getString(FeatherRuntimeController.KEY_TAWC_FAILED_VERSION))

            val logs = controller.logs()
            assertTrue(logs.any { it.contains("direct launch failed") && it.contains("EACCES") })
            assertTrue(logs.any { it.contains("tawcroot launch failed") })
        } finally {
            readyExecutor.shutdownNow()
        }
    }

    @Test
    fun preReadyExit126FallsBackFromDirectToTawcrootToProotAndPostReadyCrashDoesNotBlacklist() {
        val runtimeDir = File(tempDir, "rt-preready-fallback")
        val version = "r17-preready-126"
        seedInstalledRuntime(runtimeDir, version = version)
        val failureStore = InMemoryFailureStore()
        val attempts = CopyOnWriteArrayList<FeatherLaunch.LaunchMethod>()
        val runningLatch = CountDownLatch(1)
        val asyncEvents = Executors.newSingleThreadExecutor()

        try {
            val controller = createController(
                runtimeDir = runtimeDir,
                failureStore = failureStore,
                processFactory = { _, _, _, _, listener ->
                    FakeManagedProcess { self, _, directFailed, tawcFailed ->
                        when {
                            !directFailed -> {
                                self.launchMethod = FeatherLaunch.LaunchMethod.DIRECT
                                attempts += FeatherLaunch.LaunchMethod.DIRECT
                                asyncEvents.execute {
                                    listener.onExit(self, exitCode = 126, expected = false, readySeen = false)
                                }
                            }
                            !tawcFailed -> {
                                self.launchMethod = FeatherLaunch.LaunchMethod.TAWCROOT
                                attempts += FeatherLaunch.LaunchMethod.TAWCROOT
                                asyncEvents.execute {
                                    listener.onExit(self, exitCode = 126, expected = false, readySeen = false)
                                }
                            }
                            else -> {
                                self.launchMethod = FeatherLaunch.LaunchMethod.PROOT
                                attempts += FeatherLaunch.LaunchMethod.PROOT
                                asyncEvents.execute {
                                    listener.onReady(self, "http://127.0.0.1:3082", "proot_after_126_tok")
                                }
                            }
                        }
                    }
                },
            )
            controller.addStatusListener { snap ->
                if (snap["phase"] == "running") {
                    runningLatch.countDown()
                }
            }

            assertTrue(controller.start())
            assertTrue("Timed out waiting for proot fallback after exit 126", runningLatch.await(5, TimeUnit.SECONDS))

            assertEquals(
                listOf(
                    FeatherLaunch.LaunchMethod.DIRECT,
                    FeatherLaunch.LaunchMethod.TAWCROOT,
                    FeatherLaunch.LaunchMethod.PROOT,
                ),
                attempts.toList(),
            )
            val snap = controller.status()
            assertEquals("running", snap["phase"])
            assertEquals("proot", snap["launchMethod"])
            assertEquals(version, failureStore.getString(FeatherRuntimeController.KEY_DIRECT_FAILED_VERSION))
            assertEquals(version, failureStore.getString(FeatherRuntimeController.KEY_TAWC_FAILED_VERSION))

            val logs = controller.logs()
            assertTrue(logs.any { it.contains("direct launch exited before ready (code 126)") })
            assertTrue(logs.any { it.contains("tawcroot launch exited before ready (code 126)") })

            // Post-ready crash (readySeen == true) must transition to ERROR without blacklisting direct.
            val postReadyDir = File(tempDir, "rt-postready-crash")
            seedInstalledRuntime(postReadyDir, version = "r17-postready")
            val postReadyStore = InMemoryFailureStore()
            val postReadyAttempts = AtomicInteger(0)
            val errorLatch = CountDownLatch(1)
            val postReadyCtrl = createController(
                runtimeDir = postReadyDir,
                failureStore = postReadyStore,
                processFactory = { _, _, _, _, listener ->
                    FakeManagedProcess { self, _, _, _ ->
                        self.launchMethod = FeatherLaunch.LaunchMethod.DIRECT
                        postReadyAttempts.incrementAndGet()
                        asyncEvents.execute {
                            listener.onReady(self, "http://127.0.0.1:3083", "direct_ok_tok")
                            listener.onExit(self, exitCode = 137, expected = false, readySeen = true)
                        }
                    }
                },
            )
            postReadyCtrl.addStatusListener { s ->
                if (s["phase"] == "error") errorLatch.countDown()
            }
            assertTrue(postReadyCtrl.start())
            assertTrue("Timed out waiting for ERROR after post-ready crash", errorLatch.await(5, TimeUnit.SECONDS))
            assertEquals(1, postReadyAttempts.get())
            assertNull(postReadyStore.getString(FeatherRuntimeController.KEY_DIRECT_FAILED_VERSION))
            assertEquals("error", postReadyCtrl.status()["phase"])
            assertTrue(postReadyCtrl.status()["errorMessage"].toString().contains("137"))
        } finally {
            asyncEvents.shutdownNow()
        }
    }

    @Test
    fun uninstallConcurrentWithInstallAndStartEnforcesOperationGenRaceSafety() {
        val runtimeDir = File(tempDir, "rt-race-install")
        runtimeDir.mkdirs()
        File(runtimeDir, "stale.tmp").writeText("remove-me")
        val failureStore = InMemoryFailureStore().apply {
            putStrings(
                mapOf(
                    FeatherRuntimeController.KEY_DIRECT_FAILED_VERSION to "r16-old",
                    FeatherRuntimeController.KEY_TAWC_FAILED_VERSION to "r16-old",
                ),
            )
        }
        val installEntered = CountDownLatch(1)
        val allowInstallExit = CountDownLatch(1)
        val sawCancelled = AtomicBoolean(false)
        val processLaunched = AtomicInteger(0)
        val uninstallDone = CountDownLatch(1)
        val uninstallSnapshot = AtomicReference<Map<String, Any?>?>(null)
        val manifest = FeatherManifest.parse(schema2ManifestJson("r17-race"))

        val controller = createController(
            runtimeDir = runtimeDir,
            failureStore = failureStore,
            installRunner = { onDl, _, _, isCancelled ->
                onDl(10L * 1024L * 1024L, 100L * 1024L * 1024L)
                installEntered.countDown()
                allowInstallExit.await(5, TimeUnit.SECONDS)
                sawCancelled.set(isCancelled())
                // Deliberately return manifest despite cancellation to test stale-generation guard!
                manifest
            },
            processFactory = { _, _, _, _, _ ->
                processLaunched.incrementAndGet()
                FakeManagedProcess { _, _, _, _ -> }
            },
        )

        controller.installAndStart()
        assertTrue("installRunner did not start in time", installEntered.await(5, TimeUnit.SECONDS))

        controller.uninstall { snap ->
            uninstallSnapshot.set(snap)
            uninstallDone.countDown()
        }

        // Release installRunner so it returns a manifest under the superseded generation.
        allowInstallExit.countDown()
        assertTrue("uninstall did not complete in time", uninstallDone.await(5, TimeUnit.SECONDS))

        assertTrue("installRunner must observe isCancelled() == true after uninstall()", sawCancelled.get())
        assertEquals("Superseded install must never spawn engine process", 0, processLaunched.get())
        assertEquals("not_installed", uninstallSnapshot.get()?.get("phase"))
        assertEquals("not_installed", controller.status()["phase"])
        assertNull(controller.status()["runtimeVersion"])
        assertNull(controller.status()["errorMessage"])
        assertFalse("runtimeDir must be removed by uninstall()", runtimeDir.exists())
        assertNull(failureStore.getString(FeatherRuntimeController.KEY_DIRECT_FAILED_VERSION))
        assertNull(failureStore.getString(FeatherRuntimeController.KEY_TAWC_FAILED_VERSION))

        // Second race: installRunner throws IOException after uninstall() incremented operationGen -> must stay NOT_INSTALLED.
        val runtimeDir2 = File(tempDir, "rt-race-error")
        val entered2 = CountDownLatch(1)
        val release2 = CountDownLatch(1)
        val uninstallDone2 = CountDownLatch(1)
        val ctrl2 = createController(
            runtimeDir = runtimeDir2,
            installRunner = { _, _, _, _ ->
                entered2.countDown()
                release2.await(5, TimeUnit.SECONDS)
                throw IOException("stale network failure after uninstall")
            },
        )
        ctrl2.installAndStart()
        assertTrue(entered2.await(5, TimeUnit.SECONDS))
        ctrl2.uninstall { uninstallDone2.countDown() }
        release2.countDown()
        assertTrue(uninstallDone2.await(5, TimeUnit.SECONDS))
        assertEquals("not_installed", ctrl2.status()["phase"])
        assertNull(ctrl2.status()["errorMessage"])

        // Third race: late onReady from a pre-uninstall process must be ignored.
        val runtimeDir3 = File(tempDir, "rt-race-ready")
        seedInstalledRuntime(runtimeDir3, version = "r17-late-ready")
        val procStarted = CountDownLatch(1)
        val capturedListener = AtomicReference<FeatherRuntimeController.ProcessListener?>(null)
        val capturedProc = AtomicReference<FakeManagedProcess?>(null)
        val uninstallDone3 = CountDownLatch(1)
        val ctrl3 = createController(
            runtimeDir = runtimeDir3,
            processFactory = { _, _, _, _, listener ->
                FakeManagedProcess { self, _, _, _ ->
                    self.launchMethod = FeatherLaunch.LaunchMethod.DIRECT
                    capturedListener.set(listener)
                    capturedProc.set(self)
                    procStarted.countDown()
                }
            },
        )
        assertTrue(ctrl3.start())
        assertTrue(procStarted.await(5, TimeUnit.SECONDS))
        ctrl3.uninstall { uninstallDone3.countDown() }
        assertTrue(uninstallDone3.await(5, TimeUnit.SECONDS))
        assertTrue(capturedProc.get()!!.stopped.get())

        // Fire stale onReady after uninstall completed.
        capturedListener.get()!!.onReady(capturedProc.get()!!, "http://127.0.0.1:3099", "stale_tok")
        assertEquals("not_installed", ctrl3.status()["phase"])
        assertNull(ctrl3.status()["baseUrl"])
        assertNull(ctrl3.status()["token"])
    }

    @Test
    fun diagnosticsReturnsRealExtractTelemetrySchema2AndNativeLoadError() {
        val runtimeDir = File(tempDir, "rt-diag")
        seedInstalledRuntime(runtimeDir, version = "r17-diag-schema2")
        val rootfs = FeatherRuntimeDownloader.rootfsDirInDir(runtimeDir)
        val cacheDir = File(rootfs, "root/.cache/node-compile-cache").apply { mkdirs() }
        File(cacheDir, "chunk-a.bin").writeBytes(ByteArray(512) { 1 })
        File(cacheDir, "chunk-b.bin").writeBytes(ByteArray(1024) { 2 })

        FeatherRuntimeDownloader.persistExtractStatsInDir(
            runtimeDir,
            FeatherRuntimeDownloader.ExtractStats(
                lastExtractMs = 1850L,
                lastExtractBytes = 640_000_000L,
                lastExtractEntries = 14_200L,
                runtimeSchemaVersion = 2,
                baseLayerCached = true,
            ),
        )

        val controller = createController(
            runtimeDir = runtimeDir,
            nativeExtractorAvailable = { true },
            nativeLoadErrorProvider = { null },
        )

        val diag = controller.diagnostics()
        assertEquals(true, diag["nativeExtractorAvailable"])
        assertNull(diag["nativeLoadError"])
        assertEquals("direct", diag["launchMethod"])
        assertEquals("r17-diag-schema2", diag["runtimeVersion"])
        assertEquals(PerformanceRules.v8HeapCapMb(8L * PerformanceRules.GIB, false), diag["v8HeapCapMb"])
        val expectedRootfsBytes = File(rootfs, "opt/dsh/index.js").length() + 512L + 1024L
        assertEquals(expectedRootfsBytes, diag["rootfsBytes"])
        assertEquals(1536L, diag["compileCacheBytes"])
        assertEquals(2, diag["compileCacheFiles"])
        assertEquals(1850L, diag["lastExtractMs"])
        assertEquals(640_000_000L, diag["lastExtractBytes"])
        assertEquals(14_200L, diag["lastExtractEntries"])
        assertEquals(2, diag["runtimeSchemaVersion"])
        assertEquals(true, diag["baseLayerCached"])

        // Corrupt extract-stats.json must gracefully degrade without throwing, preserving schema from manifest.json.
        FeatherRuntimeDownloader.extractStatsFileInDir(runtimeDir).writeText("{corrupt json", Charsets.UTF_8)
        val degraded = controller.diagnostics()
        assertEquals(0L, degraded["lastExtractMs"])
        assertEquals(0L, degraded["lastExtractBytes"])
        assertEquals(0L, degraded["lastExtractEntries"])
        assertEquals(2, degraded["runtimeSchemaVersion"])
        assertEquals(false, degraded["baseLayerCached"])

        // Unavailable native extractor surfaces exact nativeLoadError string.
        val unavailableCtrl = createController(
            runtimeDir = runtimeDir,
            nativeExtractorAvailable = { false },
            nativeLoadErrorProvider = { "dlopen failed: libfeather_extract.so not found" },
        )
        val unavailDiag = unavailableCtrl.diagnostics()
        assertEquals(false, unavailDiag["nativeExtractorAvailable"])
        assertEquals("dlopen failed: libfeather_extract.so not found", unavailDiag["nativeLoadError"])
    }

    @Test
    fun asyncInitialStateCompletesBeforeFirstStatusAndSinglePassStatsMatch() {
        val runtimeDir = File(tempDir, "rt-async-init")
        seedInstalledRuntime(runtimeDir, version = "r17-async-init")
        val rootfs = FeatherRuntimeDownloader.rootfsDirInDir(runtimeDir)
        val cacheDir = File(rootfs, "root/.cache/node-compile-cache").apply { mkdirs() }
        File(cacheDir, "entry-1.bin").writeBytes(ByteArray(256) { 3 })
        File(cacheDir, "nested").apply { mkdirs() }.let { File(it, "entry-2.bin").writeBytes(ByteArray(768) { 4 }) }

        val ctrl = FeatherRuntimeController(
            runtimeDir = runtimeDir,
            prootTmpDir = File(tempDir, "proot-tmp-async"),
            nativeLibraryDir = File(tempDir, "native-libs").absolutePath,
            apiLevel = 34,
            totalMemoryBytes = 8L * PerformanceRules.GIB,
            lowRamDevice = false,
            failureStore = InMemoryFailureStore(),
            foregroundController = RecordingForegroundController(),
            syncWakeLock = {},
            refreshResolvConf = {},
            mainPoster = { action -> action() },
            elapsedRealtimeMs = { System.nanoTime() / 1_000_000L },
            installRunner = { _, _, _, _ -> throw AssertionError("unexpected install") },
            processFactory = { _, _, _, _, _ -> throw AssertionError("unexpected process") },
            loadInitialStateAsync = true,
        )
        controllersToClose += ctrl

        val firstStatus = ctrl.status()
        assertEquals("installed", firstStatus["phase"])
        assertEquals("r17-async-init", firstStatus["runtimeVersion"])

        val combined = FeatherRuntimeController.computeRootfsAndCompileCacheStats(rootfs)
        val legacyRoot = FeatherRuntimeController.computeDirectoryStats(rootfs)
        val legacyCache = FeatherRuntimeController.computeDirectoryStats(cacheDir)
        assertEquals(legacyRoot, combined.rootfs)
        assertEquals(legacyCache, combined.compileCache)
    }
}
