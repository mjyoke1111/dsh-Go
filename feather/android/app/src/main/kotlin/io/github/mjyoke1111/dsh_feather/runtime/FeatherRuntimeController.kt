package io.github.mjyoke1111.dsh_feather.runtime

import android.app.ActivityManager
import android.content.Context
import android.content.SharedPreferences
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import java.io.File
import java.io.IOException
import java.nio.file.FileVisitResult
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.Path
import java.nio.file.SimpleFileVisitor
import java.nio.file.attribute.BasicFileAttributes
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlin.math.abs

/**
 * Process-wide singleton coordinating DSH Feather's local runtime lifecycle:
 * on-demand download & SHA-256 verification, extraction, process launch,
 * backend fallback (`direct` -> `tawcroot` -> `proot`), WakeLock policy,
 * redacted log ring buffer, and `RuntimeStatus` broadcasts matching
 * `feather/lib/core/runtime_contract.dart`.
 */
class FeatherRuntimeController internal constructor(
    private val runtimeDir: File,
    private val prootTmpDir: File,
    private val nativeLibraryDir: String,
    private val apiLevel: Int,
    private val totalMemoryBytes: Long?,
    private val lowRamDevice: Boolean,
    private val failureStore: FailureStore,
    private val foregroundController: ForegroundController,
    private val syncWakeLock: () -> Unit,
    private val refreshResolvConf: (File) -> Unit,
    private val mainPoster: (() -> Unit) -> Unit,
    private val elapsedRealtimeMs: () -> Long,
    private val installRunner: (
        onDownloadProgress: (downloadedBytes: Long, totalBytes: Long) -> Unit,
        onExtractProgress: (processedBytes: Long, totalBytes: Long) -> Unit,
        onLog: (String) -> Unit,
        isCancelled: () -> Boolean,
    ) -> FeatherManifest,
    private val processFactory: (
        manifest: FeatherManifest,
        rootfs: File,
        totalMemoryBytes: Long?,
        lowRamDevice: Boolean,
        listener: ProcessListener,
    ) -> ManagedProcess,
    private val methodSelector: (
        rootfs: File,
        abi: String,
        nativeLibraryDir: String,
        apiLevel: Int,
        directFailed: Boolean,
        tawcFailed: Boolean,
    ) -> FeatherLaunch.LaunchMethod = FeatherLaunch::selectMethod,
    private val nativeExtractorAvailable: () -> Boolean = { NativeExtractor.isAvailable },
    private val nativeLoadErrorProvider: () -> String? = { NativeExtractor.loadError },
    loadInitialStateAsync: Boolean = true,
    private val rootfsStatsWalker: (File) -> Companion.RootfsDirectoryStats = Companion::computeRootfsAndCompileCacheStats,
) {

    private constructor(
        app: Context,
        memInfo: Pair<Long?, Boolean> = readDeviceMemoryInfo(app),
        downloader: FeatherRuntimeDownloader = FeatherRuntimeDownloader(),
    ) : this(
        runtimeDir = FeatherRuntimeDownloader.runtimeDir(app),
        prootTmpDir = File(app.cacheDir, "proot-tmp"),
        nativeLibraryDir = app.applicationInfo.nativeLibraryDir.orEmpty(),
        apiLevel = Build.VERSION.SDK_INT,
        totalMemoryBytes = memInfo.first,
        lowRamDevice = memInfo.second,
        failureStore = SharedPrefsFailureStore(app.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)),
        foregroundController = AndroidForegroundController(app),
        syncWakeLock = { FeatherDshService.syncWakeLock(app) },
        refreshResolvConf = { rootfs -> FeatherRuntimeDownloader.refreshResolvConf(app, rootfs) },
        mainPoster = createMainPoster(),
        elapsedRealtimeMs = { SystemClock.elapsedRealtime() },
        installRunner = { onDl, onEx, onLog, isCancelled ->
            downloader.install(
                context = app,
                onDownloadProgress = onDl,
                onExtractProgress = onEx,
                onLog = onLog,
                isCancelled = isCancelled,
            )
        },
        processFactory = { manifest, rootfs, mem, lowRam, listener ->
            RealManagedProcess(app, manifest, rootfs, mem, lowRam, listener)
        },
    )

    internal interface FailureStore {
        fun getString(key: String): String?
        fun putStrings(entries: Map<String, String>)
        fun remove(vararg keys: String)
    }

    internal interface ForegroundController {
        fun startForegroundEngine(statusText: String)
        fun stopForegroundEngine()
        fun updateNotification(statusText: String? = null)
    }

    internal interface ManagedProcess {
        val launchMethod: FeatherLaunch.LaunchMethod?
        val startupError: String?
        fun start(callerEnv: Map<String, String>, directFailed: Boolean, tawcFailed: Boolean)
        fun start(
            callerEnv: Map<String, String>,
            directFailed: Boolean,
            tawcFailed: Boolean,
            preferredMethod: FeatherLaunch.LaunchMethod?,
        ) = start(callerEnv, directFailed, tawcFailed)
        fun stop(expected: Boolean)
        fun awaitExit(timeoutMs: Long): Boolean
    }

    internal interface ProcessListener {
        fun onLog(redactedLine: String)
        fun onReady(source: ManagedProcess, baseUrl: String, token: String)
        fun onExit(source: ManagedProcess, exitCode: Int, expected: Boolean, readySeen: Boolean)
    }

    private class SharedPrefsFailureStore(private val prefs: SharedPreferences) : FailureStore {
        override fun getString(key: String): String? = prefs.getString(key, null)

        override fun putStrings(entries: Map<String, String>) {
            val editor = prefs.edit()
            for ((k, v) in entries) {
                editor.putString(k, v)
            }
            editor.apply()
        }

        override fun remove(vararg keys: String) {
            val editor = prefs.edit()
            for (k in keys) {
                editor.remove(k)
            }
            editor.apply()
        }
    }

    private class AndroidForegroundController(private val app: Context) : ForegroundController {
        override fun startForegroundEngine(statusText: String) {
            FeatherDshService.startForegroundEngine(app, statusText)
        }

        override fun stopForegroundEngine() {
            FeatherDshService.stopForegroundEngine(app)
        }

        override fun updateNotification(statusText: String?) {
            if (statusText != null) {
                FeatherDshService.updateNotification(app, statusText)
            } else {
                FeatherDshService.updateNotification(app)
            }
        }
    }

    private class RealManagedProcess(
        context: Context,
        manifest: FeatherManifest,
        rootfs: File,
        totalMemoryBytes: Long?,
        lowRamDevice: Boolean,
        listener: ProcessListener,
    ) : ManagedProcess {
        private val delegate = FeatherDshProcess(
            context = context,
            manifest = manifest,
            rootfs = rootfs,
            totalMemoryBytes = totalMemoryBytes,
            lowRamDevice = lowRamDevice,
            listener = object : FeatherDshProcess.Listener {
                override fun onLog(redactedLine: String) = listener.onLog(redactedLine)
                override fun onReady(source: FeatherDshProcess, baseUrl: String, token: String) =
                    listener.onReady(this@RealManagedProcess, baseUrl, token)
                override fun onExit(
                    source: FeatherDshProcess,
                    exitCode: Int,
                    expected: Boolean,
                    readySeen: Boolean,
                ) = listener.onExit(this@RealManagedProcess, exitCode, expected, readySeen)
            },
        )

        override val launchMethod: FeatherLaunch.LaunchMethod? get() = delegate.launchMethod
        override val startupError: String? get() = delegate.startupError

        override fun start(callerEnv: Map<String, String>, directFailed: Boolean, tawcFailed: Boolean) =
            delegate.start(callerEnv = callerEnv, directFailed = directFailed, tawcFailed = tawcFailed)

        override fun start(
            callerEnv: Map<String, String>,
            directFailed: Boolean,
            tawcFailed: Boolean,
            preferredMethod: FeatherLaunch.LaunchMethod?,
        ) = delegate.start(
            callerEnv = callerEnv,
            directFailed = directFailed,
            tawcFailed = tawcFailed,
            preferredMethod = preferredMethod,
        )

        override fun stop(expected: Boolean) = delegate.stop(expected = expected)

        override fun awaitExit(timeoutMs: Long): Boolean = delegate.awaitExit(timeoutMs)
    }

    enum class RuntimePhase(val wire: String) {
        NOT_INSTALLED("not_installed"),
        DOWNLOADING("downloading"),
        EXTRACTING("extracting"),
        INSTALLED("installed"),
        STARTING("starting"),
        RUNNING("running"),
        STOPPING("stopping"),
        ERROR("error"),
    }

    fun interface StatusListener {
        fun onStatus(snapshot: Map<String, Any?>)
    }

    private val worker = Executors.newSingleThreadExecutor { r -> Thread(r, "feather-runtime-worker") }
    private val diagnosticsWorker = Executors.newSingleThreadExecutor { r ->
        Thread(r, "feather-runtime-diagnostics").apply { isDaemon = true }
    }

    private val stateLock = Any()
    private val logLock = Any()
    private val listenersLock = Any()
    private val diagnosticsCacheLock = Any()
    private val broadcastLock = Any()

    private class PendingBroadcast(
        val phase: RuntimePhase,
        var snapshot: Map<String, Any?>,
    )

    private val listeners = LinkedHashSet<StatusListener>()
    private val logRing = ArrayDeque<String>(FeatherDshProcess.MAX_LOG_LINES)
    private val pendingBroadcasts = ArrayDeque<PendingBroadcast>()

    private var diagnosticsCacheGen: Long = 0L
    private var cachedRootfsStats: RootfsDirectoryStats? = null
    private var cachedRootfsStatsAtMs: Long = Long.MIN_VALUE
    private var cachedRootfsStatsVersion: String? = null

    val v8HeapCapMb: Int = PerformanceRules.v8HeapCapMb(totalMemoryBytes, lowRamDevice)

    private val wakeLockPolicy = WakeLockPolicy(
        onAcquire = { syncWakeLock() },
        onRelease = { syncWakeLock() },
        onRenew = { syncWakeLock() },
    )

    private var phase: RuntimePhase = RuntimePhase.NOT_INSTALLED
    private var progress: Double = 0.0
    private var downloadedBytes: Long = 0L
    private var totalBytes: Long = FeatherRuntimeDownloader.ROOTFS_SIZE_BYTES
    private var detail: String? = null
    private var baseUrl: String? = null
    private var token: String? = null
    private var installedVersion: String? = null
    private var cachedManifest: FeatherManifest? = null
    private var dshVersion: String? = null
    private var errorMessage: String? = null
    private var launchMethod: FeatherLaunch.LaunchMethod? = null

    private var activeProcess: ManagedProcess? = null
    private var operationGen: Int = 0
    private val initialStateLoaded = CountDownLatch(1)

    init {
        // Defer disk reads and manifest.json parsing off the UI thread in production.
        phase = RuntimePhase.NOT_INSTALLED
        if (loadInitialStateAsync) {
            worker.execute { loadInitialInstalledState() }
        } else {
            loadInitialInstalledState()
        }
    }

    internal fun closeForTest() {
        worker.shutdownNow()
        diagnosticsWorker.shutdownNow()
    }

    private fun awaitInitialStateBriefly() {
        if (initialStateLoaded.count > 0L) {
            runCatching { initialStateLoaded.await(INITIAL_STATE_WAIT_MS, TimeUnit.MILLISECONDS) }
        }
    }

    private fun loadInitialInstalledState() {
        val changed = try {
            val version = FeatherRuntimeDownloader.installedVersionInDir(runtimeDir)
            val manifest = if (version != null) FeatherRuntimeDownloader.loadInstalledManifestInDir(runtimeDir) else null
            synchronized(stateLock) {
                if (operationGen != 0 || phase != RuntimePhase.NOT_INSTALLED) {
                    false
                } else if (version != null && manifest != null) {
                    installedVersion = version
                    cachedManifest = manifest
                    dshVersion = manifest.dshVersion.ifEmpty { FeatherRuntimeDownloader.DSH_VERSION }
                    phase = RuntimePhase.INSTALLED
                    true
                } else {
                    false
                }
            }
        } finally {
            initialStateLoaded.countDown()
        }
        if (changed) {
            broadcastStatus()
        }
    }

    fun addStatusListener(listener: StatusListener) {
        synchronized(listenersLock) { listeners += listener }
    }

    fun removeStatusListener(listener: StatusListener) {
        synchronized(listenersLock) { listeners -= listener }
    }

    fun shouldHoldWakeLock(): Boolean = wakeLockPolicy.isHeld

    fun setTurnRunning(running: Boolean) {
        wakeLockPolicy.setTurnRunning(running)
    }

    fun renewWakeLockIfNeeded(): Boolean = wakeLockPolicy.renewIfNeeded()

    fun logs(limit: Int = FeatherDshProcess.MAX_LOG_LINES): List<String> = synchronized(logLock) {
        val capped = limit.coerceIn(0, FeatherDshProcess.MAX_LOG_LINES)
        if (capped == 0) emptyList()
        else if (logRing.size <= capped) logRing.toList()
        else logRing.toList().takeLast(capped)
    }

    fun status(): Map<String, Any?> {
        awaitInitialStateBriefly()
        return synchronized(stateLock) {
            snapshotLocked()
        }
    }

    /**
     * Computes runtime capabilities, launch method, rootfs disk footprint, and Node 24
     * compile-cache statistics. Walks the filesystem without following symlinks and
     * must be called off the UI thread (see [diagnosticsAsync]).
     */
    fun diagnostics(): Map<String, Any?> {
        val rootfs = FeatherRuntimeDownloader.rootfsDirInDir(runtimeDir)
        val (activeMethod, cachedVer, cachedMan) = synchronized(stateLock) {
            Triple(launchMethod, installedVersion, cachedManifest)
        }
        val resolvedVersion = cachedVer ?: FeatherRuntimeDownloader.installedVersionInDir(runtimeDir)
        val resolvedManifest = cachedMan ?: if (resolvedVersion != null) {
            FeatherRuntimeDownloader.loadInstalledManifestInDir(runtimeDir)
        } else {
            null
        }
        val rootfsExists = Files.isDirectory(rootfs.toPath(), LinkOption.NOFOLLOW_LINKS)
        val detectedMethod = activeMethod?.wire ?: if (rootfsExists) {
            val abi = resolvedManifest?.abi?.ifEmpty { "arm64-v8a" } ?: "arm64-v8a"
            val directFailed = resolvedVersion != null &&
                failureStore.getString(KEY_DIRECT_FAILED_VERSION) == resolvedVersion
            val tawcFailed = resolvedVersion != null &&
                failureStore.getString(KEY_TAWC_FAILED_VERSION) == resolvedVersion
            runCatching {
                methodSelector(
                    rootfs,
                    abi,
                    nativeLibraryDir,
                    apiLevel,
                    directFailed,
                    tawcFailed,
                ).wire
            }.getOrNull()
        } else {
            null
        }

        val dirStats = if (rootfsExists) {
            val nowMs = elapsedRealtimeMs()
            val (cached, gen) = synchronized(diagnosticsCacheLock) {
                val stats = cachedRootfsStats
                val hit = if (stats != null &&
                    cachedRootfsStatsVersion == resolvedVersion &&
                    cachedRootfsStatsAtMs != Long.MIN_VALUE &&
                    (nowMs - cachedRootfsStatsAtMs) in 0L until DIAGNOSTICS_CACHE_TTL_MS
                ) {
                    stats
                } else {
                    null
                }
                hit to diagnosticsCacheGen
            }
            cached ?: rootfsStatsWalker(rootfs).also { fresh ->
                synchronized(diagnosticsCacheLock) {
                    if (diagnosticsCacheGen == gen) {
                        cachedRootfsStats = fresh
                        cachedRootfsStatsAtMs = elapsedRealtimeMs()
                        cachedRootfsStatsVersion = resolvedVersion
                    }
                }
            }
        } else {
            invalidateDiagnosticsCache()
            RootfsDirectoryStats.EMPTY
        }
        val extractStats = FeatherRuntimeDownloader.loadExtractStatsInDir(runtimeDir)
        val runtimeSchemaVersion = extractStats?.runtimeSchemaVersion
            ?: resolvedManifest?.schema
            ?: 1

        return linkedMapOf(
            "nativeExtractorAvailable" to nativeExtractorAvailable(),
            "nativeLoadError" to nativeLoadErrorProvider(),
            "launchMethod" to detectedMethod,
            "runtimeVersion" to resolvedVersion,
            "v8HeapCapMb" to v8HeapCapMb,
            "rootfsBytes" to dirStats.rootfs.bytes,
            "compileCacheBytes" to dirStats.compileCache.bytes,
            "compileCacheFiles" to dirStats.compileCache.files,
            "lastExtractMs" to (extractStats?.lastExtractMs ?: 0L),
            "lastExtractBytes" to (extractStats?.lastExtractBytes ?: 0L),
            "lastExtractEntries" to (extractStats?.lastExtractEntries ?: 0L),
            "runtimeSchemaVersion" to runtimeSchemaVersion,
            "baseLayerCached" to (extractStats?.baseLayerCached ?: false),
        )
    }

    fun diagnosticsAsync(
        onSuccess: (Map<String, Any?>) -> Unit,
        onError: (Throwable) -> Unit = {},
    ) {
        diagnosticsWorker.execute {
            try {
                val snapshot = diagnostics()
                postMain { onSuccess(snapshot) }
            } catch (t: Throwable) {
                postMain { onError(t) }
            }
        }
    }

    internal fun invalidateDiagnosticsCache() {
        synchronized(diagnosticsCacheLock) {
            diagnosticsCacheGen++
            cachedRootfsStats = null
            cachedRootfsStatsAtMs = Long.MIN_VALUE
            cachedRootfsStatsVersion = null
        }
    }

    /**
     * Safely removes all entries inside `{rootfs}/root/.cache/node-compile-cache`
     * without following symlinks and returns total bytes freed. Must be called off
     * the UI thread (see [clearCompileCacheAsync]).
     */
    fun clearCompileCache(): Long {
        val rootfs = FeatherRuntimeDownloader.rootfsDirInDir(runtimeDir)
        val freed = clearCompileCacheInRootfs(rootfs)
        invalidateDiagnosticsCache()
        appendLog("[feather] cleared Node compile cache ($freed bytes freed)")
        return freed
    }

    fun clearCompileCacheAsync(
        onSuccess: (Long) -> Unit,
        onError: (Throwable) -> Unit = {},
    ) {
        diagnosticsWorker.execute {
            try {
                val freed = clearCompileCache()
                postMain { onSuccess(freed) }
            } catch (t: Throwable) {
                postMain { onError(t) }
            }
        }
    }

    /**
     * Installs the pinned arm64-v8a runtime on demand if not yet installed,
     * then immediately boots `dsh web`.
     */
    fun installAndStart(callerEnv: Map<String, String> = emptyMap()) {
        awaitInitialStateBriefly()
        val gen: Int
        val alreadyInstalled: Boolean
        synchronized(stateLock) {
            if (phase == RuntimePhase.RUNNING ||
                phase == RuntimePhase.DOWNLOADING ||
                phase == RuntimePhase.EXTRACTING ||
                phase == RuntimePhase.STARTING ||
                phase == RuntimePhase.STOPPING
            ) {
                return
            }
            alreadyInstalled = isInstalledLocked()
            if (alreadyInstalled) {
                gen = ++operationGen
                phase = RuntimePhase.STARTING
                progress = 0.0
                detail = "Starting local engine..."
                baseUrl = null
                token = null
                errorMessage = null
                launchMethod = null
            } else {
                gen = ++operationGen
                phase = RuntimePhase.DOWNLOADING
                progress = 0.0
                downloadedBytes = 0L
                totalBytes = FeatherRuntimeDownloader.ROOTFS_SIZE_BYTES
                detail = "Downloading manifest..."
                baseUrl = null
                token = null
                errorMessage = null
                launchMethod = null
            }
        }
        broadcastStatus()

        if (alreadyInstalled) {
            worker.execute { startInternal(callerEnv, gen) }
            return
        }

        worker.execute {
            if (!startForegroundIfCurrent(gen, "Downloading local engine...")) return@execute

            var lastNotifPhase: RuntimePhase? = null
            var lastNotifPct = -1
            var lastNotifTimeMs = 0L

            fun maybeUpdateInstallNotification(targetPhase: RuntimePhase, pct: Int, text: String) {
                val shouldNotify = synchronized(stateLock) {
                    if (gen != operationGen) return@synchronized false
                    val now = elapsedRealtimeMs()
                    val phaseChanged = targetPhase != lastNotifPhase
                    if (!phaseChanged && pct == lastNotifPct) return@synchronized false
                    val pctStepReached = lastNotifPct < 0 || abs(pct - lastNotifPct) >= NOTIF_PROGRESS_STEP_PCT
                    val timeElapsed = now - lastNotifTimeMs >= NOTIF_PROGRESS_INTERVAL_MS
                    if (phaseChanged || pctStepReached || timeElapsed || pct == 100) {
                        lastNotifPhase = targetPhase
                        lastNotifPct = pct
                        lastNotifTimeMs = now
                        true
                    } else {
                        false
                    }
                }
                if (shouldNotify) {
                    foregroundController.updateNotification(text)
                }
            }

            try {
                val manifest = installRunner(
                    { done, total ->
                        val safeDone = done.coerceAtLeast(0L)
                        val safeTotal = if (total > 0L) total else FeatherRuntimeDownloader.ROOTFS_SIZE_BYTES
                        val doneMb = safeDone / (1024L * 1024L)
                        val totalMb = maxOf(safeTotal / (1024L * 1024L), 1L)
                        val pct = ((safeDone * 100L) / safeTotal).toInt().coerceIn(0, 100)
                        val ratio = (safeDone.toDouble() / safeTotal.toDouble()).coerceIn(0.0, 1.0)
                        val shouldBroadcast = synchronized(stateLock) {
                            if (gen != operationGen) return@synchronized false
                            if (phase == RuntimePhase.DOWNLOADING &&
                                safeDone < downloadedBytes &&
                                safeTotal == totalBytes
                            ) {
                                return@synchronized false
                            }
                            phase = RuntimePhase.DOWNLOADING
                            downloadedBytes = safeDone
                            totalBytes = safeTotal
                            progress = ratio
                            detail = "Downloading $doneMb / $totalMb MB"
                            true
                        }
                        if (shouldBroadcast) {
                            maybeUpdateInstallNotification(
                                RuntimePhase.DOWNLOADING,
                                pct,
                                "Downloading local engine · $pct%",
                            )
                            broadcastStatus()
                        }
                    },
                    { done, total ->
                        val safeTotal = if (total > 0L) total else FeatherRuntimeDownloader.ROOTFS_SIZE_BYTES
                        val pct = ((done * 100L) / safeTotal).toInt().coerceIn(0, 100)
                        val ratio = (done.toDouble() / safeTotal.toDouble()).coerceIn(0.0, 1.0)
                        val shouldBroadcast = synchronized(stateLock) {
                            if (gen != operationGen) return@synchronized false
                            phase = RuntimePhase.EXTRACTING
                            downloadedBytes = done
                            totalBytes = safeTotal
                            progress = ratio
                            detail = "Extracting $pct%"
                            true
                        }
                        if (shouldBroadcast) {
                            maybeUpdateInstallNotification(
                                RuntimePhase.EXTRACTING,
                                pct,
                                "Extracting local engine · $pct%",
                            )
                            broadcastStatus()
                        }
                    },
                    ::appendLog,
                    { synchronized(stateLock) { gen != operationGen } },
                )

                invalidateDiagnosticsCache()
                val proceed = synchronized(stateLock) {
                    if (gen != operationGen) return@synchronized false
                    installedVersion = manifest.runtimeVersion
                    cachedManifest = manifest
                    dshVersion = manifest.dshVersion.ifEmpty { FeatherRuntimeDownloader.DSH_VERSION }
                    phase = RuntimePhase.INSTALLED
                    progress = 1.0
                    detail = "Runtime installed"
                    errorMessage = null
                    true
                }
                if (!proceed) {
                    stopForegroundIfCurrent(gen)
                    return@execute
                }
                broadcastStatus()

                val startAllowed = synchronized(stateLock) {
                    if (gen != operationGen) return@synchronized false
                    phase = RuntimePhase.STARTING
                    progress = 0.0
                    detail = "Starting local engine..."
                    true
                }
                if (!startAllowed) {
                    stopForegroundIfCurrent(gen)
                    return@execute
                }
                broadcastStatus()

                startInternal(callerEnv, gen)
            } catch (e: Throwable) {
                invalidateDiagnosticsCache()
                stopForegroundIfCurrent(gen)
                val msg = e.message?.takeIf { it.isNotBlank() } ?: e.javaClass.simpleName
                appendLog("[feather] install failed: $msg")
                val shouldBroadcast = synchronized(stateLock) {
                    if (gen != operationGen) return@synchronized false
                    phase = RuntimePhase.ERROR
                    errorMessage = msg
                    detail = null
                    true
                }
                if (shouldBroadcast) broadcastStatus()
            }
        }
    }

    /** Starts the already-installed local DSH runtime. Returns false if not installed. */
    fun start(callerEnv: Map<String, String> = emptyMap()): Boolean {
        awaitInitialStateBriefly()
        val gen: Int
        synchronized(stateLock) {
            if (phase == RuntimePhase.RUNNING ||
                phase == RuntimePhase.STARTING ||
                phase == RuntimePhase.DOWNLOADING ||
                phase == RuntimePhase.EXTRACTING ||
                phase == RuntimePhase.STOPPING
            ) {
                return true
            }
            if (!isInstalledLocked()) {
                return false
            }
            gen = ++operationGen
            phase = RuntimePhase.STARTING
            progress = 0.0
            detail = "Starting local engine..."
            baseUrl = null
            token = null
            errorMessage = null
            launchMethod = null
        }
        broadcastStatus()
        worker.execute { startInternal(callerEnv, gen) }
        return true
    }

    fun stop(onStopped: (() -> Unit)? = null) {
        wakeLockPolicy.setEngineRunning(false)
        val stopGen: Int
        val proc: ManagedProcess?
        val needsStop: Boolean
        val wasInstalling: Boolean
        synchronized(stateLock) {
            stopGen = ++operationGen
            proc = activeProcess
            wasInstalling = phase == RuntimePhase.DOWNLOADING || phase == RuntimePhase.EXTRACTING
            needsStop = proc != null ||
                phase == RuntimePhase.STARTING ||
                phase == RuntimePhase.RUNNING ||
                phase == RuntimePhase.STOPPING
            if (needsStop) {
                phase = RuntimePhase.STOPPING
                detail = "Stopping local engine..."
                baseUrl = null
                token = null
                errorMessage = null
            } else if (wasInstalling) {
                phase = if (isInstalledLocked()) RuntimePhase.INSTALLED else RuntimePhase.NOT_INSTALLED
                detail = null
                errorMessage = null
            }
        }
        broadcastStatus()

        if (!needsStop) {
            if (wasInstalling) {
                stopForegroundIfCurrent(stopGen)
            }
            onStopped?.let { postMain(it) }
            return
        }

        worker.execute {
            try {
                proc?.stop(expected = true)
                proc?.awaitExit(10_000L)
            } finally {
                stopForegroundIfCurrent(stopGen)
                synchronized(stateLock) {
                    if (activeProcess === proc) activeProcess = null
                    if (phase == RuntimePhase.STOPPING && stopGen == operationGen) {
                        phase = if (isInstalledLocked()) RuntimePhase.INSTALLED else RuntimePhase.NOT_INSTALLED
                        detail = null
                        errorMessage = null
                        baseUrl = null
                        token = null
                    }
                }
                broadcastStatus()
                onStopped?.let { postMain(it) }
            }
        }
    }

    fun uninstall(onComplete: (Map<String, Any?>) -> Unit = {}) {
        wakeLockPolicy.reset()
        val uninstallGen: Int
        val proc: ManagedProcess?
        synchronized(stateLock) {
            uninstallGen = ++operationGen
            proc = activeProcess
            phase = RuntimePhase.STOPPING
            detail = "Removing runtime..."
            baseUrl = null
            token = null
            errorMessage = null
        }
        broadcastStatus()

        worker.execute {
            try {
                proc?.stop(expected = true)
                proc?.awaitExit(10_000L)
                stopForegroundIfCurrent(uninstallGen)
                FeatherLaunch.clearPreparedDirectCache()
                FeatherRuntimeDownloader.deleteRecursivelySafely(runtimeDir)
                FeatherRuntimeDownloader.deleteRecursivelySafely(prootTmpDir)
                invalidateDiagnosticsCache()
                failureStore.remove(KEY_DIRECT_FAILED_VERSION, KEY_TAWC_FAILED_VERSION)
                appendLog("[feather] local runtime uninstalled")
            } catch (e: Throwable) {
                appendLog("[feather] uninstall cleanup warning: ${e.message ?: e.javaClass.simpleName}")
            } finally {
                var shouldBroadcast = false
                val snapshot = synchronized(stateLock) {
                    if (activeProcess === proc) activeProcess = null
                    if (uninstallGen == operationGen) {
                        installedVersion = null
                        cachedManifest = null
                        dshVersion = null
                        launchMethod = null
                        downloadedBytes = 0L
                        totalBytes = FeatherRuntimeDownloader.ROOTFS_SIZE_BYTES
                        progress = 0.0
                        detail = null
                        baseUrl = null
                        token = null
                        errorMessage = null
                        phase = RuntimePhase.NOT_INSTALLED
                        shouldBroadcast = true
                    }
                    snapshotLocked()
                }
                if (shouldBroadcast) broadcastStatus()
                postMain { onComplete(snapshot) }
            }
        }
    }

    private fun startInternal(callerEnv: Map<String, String>, expectedGen: Int) {
        val rootfs = FeatherRuntimeDownloader.rootfsDirInDir(runtimeDir)
        val currentVer = FeatherRuntimeDownloader.installedVersionInDir(runtimeDir)
        val manifest = if (currentVer == null) {
            synchronized(stateLock) {
                installedVersion = null
                cachedManifest = null
                dshVersion = null
            }
            null
        } else {
            val cached = synchronized(stateLock) {
                cachedManifest?.takeIf { it.runtimeVersion == currentVer }
            }
            cached ?: FeatherRuntimeDownloader.loadInstalledManifestInDir(runtimeDir)?.also { loaded ->
                synchronized(stateLock) {
                    installedVersion = currentVer
                    cachedManifest = loaded
                    dshVersion = loaded.dshVersion.ifEmpty { FeatherRuntimeDownloader.DSH_VERSION }
                }
            }
        }
        if (!rootfs.isDirectory || manifest == null) {
            stopForegroundIfCurrent(expectedGen)
            synchronized(stateLock) {
                if (expectedGen != operationGen) return
                phase = RuntimePhase.ERROR
                errorMessage = "Installed runtime files are incomplete"
                detail = null
            }
            broadcastStatus()
            return
        }

        if (!startForegroundIfCurrent(expectedGen, "Starting local engine...")) return
        refreshResolvConf(rootfs)

        var currentDirectFailed = failureStore.getString(KEY_DIRECT_FAILED_VERSION) == manifest.runtimeVersion
        var currentTawcFailed = failureStore.getString(KEY_TAWC_FAILED_VERSION) == manifest.runtimeVersion

        val listener = object : ProcessListener {
            override fun onLog(redactedLine: String) {
                appendRedactedLog(redactedLine)
            }

            override fun onReady(source: ManagedProcess, baseUrl: String, token: String) {
                val updated = synchronized(stateLock) {
                    if (source !== activeProcess || expectedGen != operationGen) return@synchronized false
                    this@FeatherRuntimeController.phase = RuntimePhase.RUNNING
                    this@FeatherRuntimeController.baseUrl = baseUrl
                    this@FeatherRuntimeController.token = token
                    this@FeatherRuntimeController.detail = "Local engine active"
                    this@FeatherRuntimeController.errorMessage = null
                    this@FeatherRuntimeController.launchMethod = source.launchMethod
                    true
                }
                if (!updated) return
                wakeLockPolicy.setEngineRunning(true)
                foregroundController.updateNotification()
                broadcastStatus()
            }

            override fun onExit(source: ManagedProcess, exitCode: Int, expected: Boolean, readySeen: Boolean) {
                val isCurrent = synchronized(stateLock) {
                    source === activeProcess && expectedGen == operationGen
                }
                if (!isCurrent) return
                wakeLockPolicy.setEngineRunning(false)

                // Automatic fallback when direct or tawcroot fails before DSH ever came up (e.g. seccomp SIGSYS).
                if (!expected && !readySeen) {
                    val method = source.launchMethod
                    val shouldRetry = synchronized(stateLock) {
                        source === activeProcess && expectedGen == operationGen &&
                            (method == FeatherLaunch.LaunchMethod.DIRECT || method == FeatherLaunch.LaunchMethod.TAWCROOT)
                    }
                    if (shouldRetry && method != null) {
                        when (method) {
                            FeatherLaunch.LaunchMethod.DIRECT -> {
                                failureStore.putStrings(mapOf(KEY_DIRECT_FAILED_VERSION to manifest.runtimeVersion))
                                appendLog("[feather] direct launch exited before ready (code $exitCode); falling back")
                            }
                            FeatherLaunch.LaunchMethod.TAWCROOT -> {
                                failureStore.putStrings(mapOf(KEY_TAWC_FAILED_VERSION to manifest.runtimeVersion))
                                appendLog("[feather] tawcroot launch exited before ready (code $exitCode); falling back to proot")
                            }
                            FeatherLaunch.LaunchMethod.PROOT -> Unit
                        }
                        val scheduledRetry = synchronized(stateLock) {
                            if (source !== activeProcess || expectedGen != operationGen) {
                                return@synchronized false
                            }
                            activeProcess = null
                            phase = RuntimePhase.STARTING
                            detail = "Retrying with fallback launcher..."
                            baseUrl = null
                            token = null
                            errorMessage = null
                            true
                        }
                        if (scheduledRetry) {
                            broadcastStatus()
                            worker.execute { startInternal(callerEnv, expectedGen) }
                        }
                        return
                    }
                }

                val updated = synchronized(stateLock) {
                    if (source !== activeProcess || expectedGen != operationGen) return@synchronized false
                    activeProcess = null
                    baseUrl = null
                    token = null
                    if (expected) {
                        phase = if (isInstalledLocked()) RuntimePhase.INSTALLED else RuntimePhase.NOT_INSTALLED
                        detail = null
                        errorMessage = null
                    } else {
                        phase = RuntimePhase.ERROR
                        detail = null
                        errorMessage = source.startupError ?: "Local engine exited unexpectedly (code $exitCode)"
                    }
                    true
                }
                if (updated) {
                    stopForegroundIfCurrent(expectedGen)
                    broadcastStatus()
                }
            }
        }

        // Synchronous direct -> tawcroot -> proot fallback loop for launch-time failures
        // (e.g. execve EACCES / W^X / writeDevView IOException or IllegalStateException).
        var attempts = 0
        while (attempts++ < 3) {
            val plannedMethod = methodSelector(
                rootfs,
                manifest.abi,
                nativeLibraryDir,
                apiLevel,
                currentDirectFailed,
                currentTawcFailed,
            )

            val proc = processFactory(
                manifest,
                rootfs,
                totalMemoryBytes,
                lowRamDevice,
                listener,
            )

            val published = synchronized(stateLock) {
                if (expectedGen != operationGen) return@synchronized false
                activeProcess = proc
                true
            }
            if (!published) {
                stopForegroundIfCurrent(expectedGen)
                return
            }

            try {
                proc.start(
                    callerEnv = callerEnv,
                    directFailed = currentDirectFailed,
                    tawcFailed = currentTawcFailed,
                    preferredMethod = plannedMethod,
                )
                synchronized(stateLock) {
                    if (activeProcess === proc && expectedGen == operationGen) {
                        launchMethod = proc.launchMethod
                    }
                }
                broadcastStatus()
                return
            } catch (e: Throwable) {
                val msg = e.message?.takeIf { it.isNotBlank() } ?: e.javaClass.simpleName
                val failedMethod = proc.launchMethod ?: plannedMethod
                proc.stop(expected = false)
                proc.awaitExit(3_000L)

                val stillCurrent = synchronized(stateLock) {
                    if (activeProcess === proc) activeProcess = null
                    expectedGen == operationGen
                }
                if (!stillCurrent) {
                    stopForegroundIfCurrent(expectedGen)
                    return
                }

                val canFallback = when (failedMethod) {
                    FeatherLaunch.LaunchMethod.DIRECT -> !currentDirectFailed
                    FeatherLaunch.LaunchMethod.TAWCROOT -> !currentTawcFailed
                    FeatherLaunch.LaunchMethod.PROOT -> false
                }
                if (canFallback) {
                    val updates = LinkedHashMap<String, String>(2)
                    when (failedMethod) {
                        FeatherLaunch.LaunchMethod.DIRECT -> {
                            currentDirectFailed = true
                            updates[KEY_DIRECT_FAILED_VERSION] = manifest.runtimeVersion
                            appendLog("[feather] direct launch failed ($msg); falling back")
                        }
                        FeatherLaunch.LaunchMethod.TAWCROOT -> {
                            if (plannedMethod == FeatherLaunch.LaunchMethod.DIRECT && !currentDirectFailed) {
                                currentDirectFailed = true
                                updates[KEY_DIRECT_FAILED_VERSION] = manifest.runtimeVersion
                            }
                            currentTawcFailed = true
                            updates[KEY_TAWC_FAILED_VERSION] = manifest.runtimeVersion
                            appendLog("[feather] tawcroot launch failed ($msg); falling back to proot")
                        }
                        FeatherLaunch.LaunchMethod.PROOT -> Unit
                    }
                    if (updates.isNotEmpty()) {
                        failureStore.putStrings(updates)
                    }

                    val shouldRetry = synchronized(stateLock) {
                        if (expectedGen != operationGen) return@synchronized false
                        phase = RuntimePhase.STARTING
                        detail = "Retrying with fallback launcher..."
                        baseUrl = null
                        token = null
                        errorMessage = null
                        true
                    }
                    if (shouldRetry) {
                        broadcastStatus()
                        continue
                    }
                    stopForegroundIfCurrent(expectedGen)
                    return
                }

                appendLog("[feather] process launch failed: $msg")
                stopForegroundIfCurrent(expectedGen)
                val shouldBroadcast = synchronized(stateLock) {
                    if (expectedGen != operationGen) return@synchronized false
                    phase = RuntimePhase.ERROR
                    errorMessage = msg
                    detail = null
                    baseUrl = null
                    token = null
                    true
                }
                if (shouldBroadcast) broadcastStatus()
                return
            }
        }
    }

    private fun isInstalledLocked(): Boolean {
        if (installedVersion != null && cachedManifest != null) {
            return true
        }
        val ver = FeatherRuntimeDownloader.installedVersionInDir(runtimeDir)
        if (ver == null) {
            installedVersion = null
            cachedManifest = null
            dshVersion = null
            return false
        }
        val manifest = FeatherRuntimeDownloader.loadInstalledManifestInDir(runtimeDir)
        if (manifest == null) {
            installedVersion = null
            cachedManifest = null
            dshVersion = null
            return false
        }
        installedVersion = ver
        cachedManifest = manifest
        dshVersion = manifest.dshVersion.ifEmpty { FeatherRuntimeDownloader.DSH_VERSION }
        return true
    }

    private fun snapshotLocked(): Map<String, Any?> = linkedMapOf(
        "phase" to phase.wire,
        "progress" to progress.coerceIn(0.0, 1.0),
        "downloadedBytes" to downloadedBytes,
        "totalBytes" to totalBytes,
        "detail" to detail,
        "baseUrl" to baseUrl,
        "token" to token,
        "workspaceDir" to if (installedVersion != null) FeatherRuntimeDownloader.WORKSPACE_GUEST_PATH else null,
        "runtimeVersion" to installedVersion,
        "dshVersion" to dshVersion,
        "v8HeapCapMb" to v8HeapCapMb,
        "errorMessage" to errorMessage,
        "launchMethod" to launchMethod?.wire,
    )

    private fun startForegroundIfCurrent(gen: Int, statusText: String): Boolean = synchronized(stateLock) {
        if (gen != operationGen) return@synchronized false
        foregroundController.startForegroundEngine(statusText)
        true
    }

    private fun stopForegroundIfCurrent(gen: Int) {
        synchronized(stateLock) {
            if (gen == operationGen) {
                foregroundController.stopForegroundEngine()
            }
        }
    }

    private fun postMain(action: () -> Unit) {
        mainPoster(action)
    }

    private fun broadcastStatus() {
        val queued: PendingBroadcast? = synchronized(stateLock) {
            val currentPhase = phase
            val snapshot = snapshotLocked()
            synchronized(broadcastLock) {
                val tail = pendingBroadcasts.lastOrNull()
                if (tail != null && tail.phase == currentPhase) {
                    tail.snapshot = snapshot
                    null
                } else {
                    PendingBroadcast(currentPhase, snapshot).also {
                        pendingBroadcasts.addLast(it)
                    }
                }
            }
        }
        if (queued == null) return
        try {
            postMain {
                val next = synchronized(broadcastLock) {
                    if (pendingBroadcasts.isEmpty()) null else pendingBroadcasts.removeFirst().snapshot
                } ?: return@postMain
                val targets = synchronized(listenersLock) { listeners.toList() }
                for (target in targets) {
                    runCatching { target.onStatus(next) }
                }
            }
        } catch (t: Throwable) {
            synchronized(broadcastLock) {
                pendingBroadcasts.remove(queued)
            }
            throw t
        }
    }

    private fun appendLog(line: String) {
        appendRedactedLog(FeatherLogRedactor.redactStateless(line))
    }

    private fun appendRedactedLog(redactedLine: String) {
        synchronized(logLock) {
            if (logRing.size >= FeatherDshProcess.MAX_LOG_LINES) logRing.removeFirst()
            logRing.addLast(redactedLine)
        }
    }

    companion object {
        private const val PREFS_NAME = "dsh_feather_runtime_prefs"
        internal const val KEY_DIRECT_FAILED_VERSION = "direct_failed_version"
        internal const val KEY_TAWC_FAILED_VERSION = "tawc_failed_version"
        private const val NOTIF_PROGRESS_STEP_PCT = 5
        private const val NOTIF_PROGRESS_INTERVAL_MS = 2_000L
        private const val INITIAL_STATE_WAIT_MS = 50L
        internal const val DIAGNOSTICS_CACHE_TTL_MS = 5_000L
        private val COMPILE_CACHE_SEGMENTS = listOf("root", ".cache", "node-compile-cache")

        private fun readDeviceMemoryInfo(app: Context): Pair<Long?, Boolean> = runCatching {
            val am = app.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
            val info = ActivityManager.MemoryInfo()
            am.getMemoryInfo(info)
            info.totalMem.takeIf { it > 0L } to am.isLowRamDevice
        }.getOrDefault(null to false)

        private fun createMainPoster(): (() -> Unit) -> Unit {
            val mainHandler = Handler(Looper.getMainLooper())
            return { action ->
                mainHandler.post(action)
            }
        }

        internal data class DirectoryStats(val bytes: Long, val files: Int) {
            companion object {
                val EMPTY = DirectoryStats(0L, 0)
            }
        }

        internal data class RootfsDirectoryStats(
            val rootfs: DirectoryStats,
            val compileCache: DirectoryStats,
        ) {
            companion object {
                val EMPTY = RootfsDirectoryStats(DirectoryStats.EMPTY, DirectoryStats.EMPTY)
            }
        }

        /**
         * Single-pass `walkFileTree` over [rootfs] (never following symlinks) that computes
         * both total rootfs bytes and `root/.cache/node-compile-cache` bytes/file count at once.
         */
        internal fun computeRootfsAndCompileCacheStats(rootfs: File): RootfsDirectoryStats {
            val rootPath = rootfs.toPath()
            if (Files.isSymbolicLink(rootPath) || !Files.isDirectory(rootPath, LinkOption.NOFOLLOW_LINKS)) {
                return RootfsDirectoryStats.EMPTY
            }
            val cachePath = resolveCompileCacheDir(rootfs)?.toPath()
            var rootfsBytes = 0L
            var rootfsFiles = 0
            var cacheBytes = 0L
            var cacheFiles = 0
            var cacheDepth = 0
            runCatching {
                Files.walkFileTree(
                    rootPath,
                    object : SimpleFileVisitor<Path>() {
                        override fun preVisitDirectory(
                            d: Path,
                            attrs: BasicFileAttributes,
                        ): FileVisitResult {
                            if (attrs.isSymbolicLink) return FileVisitResult.SKIP_SUBTREE
                            if (cachePath != null && (cacheDepth > 0 || d == cachePath)) {
                                cacheDepth++
                            }
                            return FileVisitResult.CONTINUE
                        }

                        override fun postVisitDirectory(
                            d: Path,
                            exc: IOException?,
                        ): FileVisitResult {
                            if (cacheDepth > 0) {
                                cacheDepth--
                            }
                            return FileVisitResult.CONTINUE
                        }

                        override fun visitFile(
                            file: Path,
                            attrs: BasicFileAttributes,
                        ): FileVisitResult {
                            if (attrs.isRegularFile) {
                                val sz = attrs.size().coerceAtLeast(0L)
                                rootfsBytes += sz
                                rootfsFiles++
                                if (cacheDepth > 0) {
                                    cacheBytes += sz
                                    cacheFiles++
                                }
                            }
                            return FileVisitResult.CONTINUE
                        }

                        override fun visitFileFailed(file: Path, exc: IOException): FileVisitResult =
                            FileVisitResult.CONTINUE
                    },
                )
            }
            return RootfsDirectoryStats(
                rootfs = DirectoryStats(bytes = rootfsBytes, files = rootfsFiles),
                compileCache = DirectoryStats(bytes = cacheBytes, files = cacheFiles),
            )
        }

        /**
         * Resolves `{rootfs}/root/.cache/node-compile-cache` only when every path segment
         * from [rootfs] downward is a real directory (never following symlinks).
         */
        internal fun resolveCompileCacheDir(rootfs: File): File? {
            var current = rootfs
            if (Files.isSymbolicLink(current.toPath()) ||
                !Files.isDirectory(current.toPath(), LinkOption.NOFOLLOW_LINKS)
            ) {
                return null
            }
            for (segment in COMPILE_CACHE_SEGMENTS) {
                current = File(current, segment)
                val path = current.toPath()
                if (Files.isSymbolicLink(path) || !Files.isDirectory(path, LinkOption.NOFOLLOW_LINKS)) {
                    return null
                }
            }
            return current
        }

        /**
         * Walks [dir] without following symlinks and sums apparent regular-file bytes
         * and regular-file count, tolerating concurrent deletions or unreadable entries.
         */
        internal fun computeDirectoryStats(dir: File): DirectoryStats {
            val rootPath = dir.toPath()
            if (Files.isSymbolicLink(rootPath) || !Files.isDirectory(rootPath, LinkOption.NOFOLLOW_LINKS)) {
                return DirectoryStats.EMPTY
            }
            var totalBytes = 0L
            var fileCount = 0
            runCatching {
                Files.walkFileTree(
                    rootPath,
                    object : SimpleFileVisitor<Path>() {
                        override fun preVisitDirectory(
                            d: Path,
                            attrs: BasicFileAttributes,
                        ): FileVisitResult =
                            if (attrs.isSymbolicLink) FileVisitResult.SKIP_SUBTREE else FileVisitResult.CONTINUE

                        override fun visitFile(
                            file: Path,
                            attrs: BasicFileAttributes,
                        ): FileVisitResult {
                            if (attrs.isRegularFile) {
                                totalBytes += attrs.size().coerceAtLeast(0L)
                                fileCount++
                            }
                            return FileVisitResult.CONTINUE
                        }

                        override fun visitFileFailed(file: Path, exc: IOException): FileVisitResult =
                            FileVisitResult.CONTINUE
                    },
                )
            }
            return DirectoryStats(bytes = totalBytes, files = fileCount)
        }

        /**
         * Deletes all entries inside `{rootfs}/root/.cache/node-compile-cache` safely
         * without following symlinks, preserving the empty cache directory and returning
         * total regular-file bytes freed.
         */
        internal fun clearCompileCacheInRootfs(rootfs: File): Long {
            val cacheDir = resolveCompileCacheDir(rootfs) ?: return 0L
            var freedBytes = 0L

            fun deleteTreeCountingBytes(target: Path, keepRoot: Boolean) {
                val attrs = runCatching {
                    Files.readAttributes(target, BasicFileAttributes::class.java, LinkOption.NOFOLLOW_LINKS)
                }.getOrNull() ?: return

                if (attrs.isSymbolicLink) {
                    if (!keepRoot) {
                        runCatching { Files.deleteIfExists(target) }
                    }
                    return
                }
                if (attrs.isDirectory) {
                    val file = target.toFile()
                    if (!file.canWrite()) {
                        runCatching { file.setWritable(true) }
                    }
                    val children = runCatching {
                        Files.newDirectoryStream(target).use { stream -> stream.toList() }
                    }.getOrDefault(emptyList())
                    for (child in children) {
                        deleteTreeCountingBytes(child, keepRoot = false)
                    }
                    if (!keepRoot) {
                        runCatching { Files.deleteIfExists(target) }
                    }
                    return
                }
                val size = if (attrs.isRegularFile) attrs.size().coerceAtLeast(0L) else 0L
                val file = target.toFile()
                if (!file.canWrite()) {
                    runCatching { file.setWritable(true) }
                }
                val deleted = runCatching { Files.deleteIfExists(target) }.getOrDefault(false)
                if (deleted) {
                    freedBytes += size
                }
            }

            deleteTreeCountingBytes(cacheDir.toPath(), keepRoot = true)
            return freedBytes
        }

        @Volatile
        private var instance: FeatherRuntimeController? = null

        fun get(context: Context): FeatherRuntimeController =
            instance ?: synchronized(this) {
                instance ?: FeatherRuntimeController(context.applicationContext).also { instance = it }
            }
    }
}
