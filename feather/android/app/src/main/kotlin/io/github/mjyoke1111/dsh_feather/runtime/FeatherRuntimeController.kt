package io.github.mjyoke1111.dsh_feather.runtime

import android.app.ActivityManager
import android.content.Context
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
import java.util.concurrent.Executors
import kotlin.math.abs

/**
 * Process-wide singleton coordinating DSH Feather's local runtime lifecycle:
 * on-demand download & SHA-256 verification, extraction, process launch,
 * backend fallback (`direct` -> `tawcroot` -> `proot`), WakeLock policy,
 * redacted log ring buffer, and `RuntimeStatus` broadcasts matching
 * `feather/lib/core/runtime_contract.dart`.
 */
class FeatherRuntimeController private constructor(private val app: Context) {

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

    private val mainHandler = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor { r -> Thread(r, "feather-runtime-worker") }
    private val diagnosticsWorker = Executors.newSingleThreadExecutor { r ->
        Thread(r, "feather-runtime-diagnostics").apply { isDaemon = true }
    }
    private val prefs = app.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private val downloader = FeatherRuntimeDownloader()

    private val stateLock = Any()
    private val logLock = Any()
    private val listenersLock = Any()

    private val listeners = LinkedHashSet<StatusListener>()
    private val logRing = ArrayDeque<String>(FeatherDshProcess.MAX_LOG_LINES)

    private val totalMemoryBytes: Long?
    private val lowRamDevice: Boolean
    val v8HeapCapMb: Int

    private val wakeLockPolicy = WakeLockPolicy(
        onAcquire = { FeatherDshService.syncWakeLock(app) },
        onRelease = { FeatherDshService.syncWakeLock(app) },
        onRenew = { FeatherDshService.syncWakeLock(app) },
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

    private var activeProcess: FeatherDshProcess? = null
    private var operationGen: Int = 0

    init {
        val (memBytes, lowRam) = runCatching {
            val am = app.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
            val info = ActivityManager.MemoryInfo()
            am.getMemoryInfo(info)
            info.totalMem.takeIf { it > 0L } to am.isLowRamDevice
        }.getOrDefault(null to false)
        totalMemoryBytes = memBytes
        lowRamDevice = lowRam
        v8HeapCapMb = PerformanceRules.v8HeapCapMb(totalMemoryBytes, lowRamDevice)

        // Defer disk reads and manifest.json parsing off the UI thread.
        phase = RuntimePhase.NOT_INSTALLED
        worker.execute { loadInitialInstalledState() }
    }

    private fun loadInitialInstalledState() {
        val version = FeatherRuntimeDownloader.installedVersion(app)
        val manifest = if (version != null) FeatherRuntimeDownloader.loadInstalledManifest(app) else null
        val changed = synchronized(stateLock) {
            if (operationGen != 0 || phase != RuntimePhase.NOT_INSTALLED) {
                return@synchronized false
            }
            if (version != null && manifest != null) {
                installedVersion = version
                cachedManifest = manifest
                dshVersion = manifest.dshVersion.ifEmpty { FeatherRuntimeDownloader.DSH_VERSION }
                phase = RuntimePhase.INSTALLED
                true
            } else {
                false
            }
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

    fun status(): Map<String, Any?> = synchronized(stateLock) {
        snapshotLocked()
    }

    fun isInstalled(): Boolean = synchronized(stateLock) { isInstalledLocked() }

    /**
     * Computes runtime capabilities, launch method, rootfs disk footprint, and Node 24
     * compile-cache statistics. Walks the filesystem without following symlinks and
     * must be called off the UI thread (see [diagnosticsAsync]).
     */
    fun diagnostics(): Map<String, Any?> {
        val rootfs = FeatherRuntimeDownloader.rootfsDir(app)
        val (activeMethod, cachedVer, cachedMan) = synchronized(stateLock) {
            Triple(launchMethod, installedVersion, cachedManifest)
        }
        val resolvedVersion = cachedVer ?: FeatherRuntimeDownloader.installedVersion(app)
        val resolvedManifest = cachedMan ?: if (resolvedVersion != null) {
            FeatherRuntimeDownloader.loadInstalledManifest(app)
        } else {
            null
        }
        val rootfsExists = Files.isDirectory(rootfs.toPath(), LinkOption.NOFOLLOW_LINKS)
        val detectedMethod = activeMethod?.wire ?: if (rootfsExists) {
            val abi = resolvedManifest?.abi?.ifEmpty { "arm64-v8a" } ?: "arm64-v8a"
            val directFailed = resolvedVersion != null &&
                prefs.getString(KEY_DIRECT_FAILED_VERSION, null) == resolvedVersion
            val tawcFailed = resolvedVersion != null &&
                prefs.getString(KEY_TAWC_FAILED_VERSION, null) == resolvedVersion
            runCatching {
                FeatherLaunch.selectMethod(
                    rootfs = rootfs,
                    abi = abi,
                    nativeLibraryDir = app.applicationInfo.nativeLibraryDir,
                    apiLevel = Build.VERSION.SDK_INT,
                    directFailed = directFailed,
                    tawcFailed = tawcFailed,
                ).wire
            }.getOrNull()
        } else {
            null
        }

        val rootfsStats = if (rootfsExists) computeDirectoryStats(rootfs) else DirectoryStats.EMPTY
        val compileCacheDir = resolveCompileCacheDir(rootfs)
        val compileCacheStats = if (compileCacheDir != null) {
            computeDirectoryStats(compileCacheDir)
        } else {
            DirectoryStats.EMPTY
        }

        return linkedMapOf(
            "nativeExtractorAvailable" to NativeExtractor.isAvailable,
            "launchMethod" to detectedMethod,
            "runtimeVersion" to resolvedVersion,
            "v8HeapCapMb" to v8HeapCapMb,
            "rootfsBytes" to rootfsStats.bytes,
            "compileCacheBytes" to compileCacheStats.bytes,
            "compileCacheFiles" to compileCacheStats.files,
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

    /**
     * Safely removes all entries inside `{rootfs}/root/.cache/node-compile-cache`
     * without following symlinks and returns total bytes freed. Must be called off
     * the UI thread (see [clearCompileCacheAsync]).
     */
    fun clearCompileCache(): Long {
        val rootfs = FeatherRuntimeDownloader.rootfsDir(app)
        val freed = clearCompileCacheInRootfs(rootfs)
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
                    val now = SystemClock.elapsedRealtime()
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
                    FeatherDshService.updateNotification(app, text)
                }
            }

            try {
                val manifest = downloader.install(
                    context = app,
                    onDownloadProgress = { done, total ->
                        val safeDone = done.coerceAtLeast(0L)
                        val safeTotal = if (total > 0L) total else FeatherRuntimeDownloader.ROOTFS_SIZE_BYTES
                        val doneMb = safeDone / (1024L * 1024L)
                        val totalMb = maxOf(safeTotal / (1024L * 1024L), 1L)
                        val pct = ((safeDone * 100L) / safeTotal).toInt().coerceIn(0, 100)
                        val ratio = (safeDone.toDouble() / safeTotal.toDouble()).coerceIn(0.0, 1.0)
                        val shouldBroadcast = synchronized(stateLock) {
                            if (gen != operationGen) return@synchronized false
                            if (safeDone < downloadedBytes && safeTotal == totalBytes) return@synchronized false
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
                    onExtractProgress = { done, total ->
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
                    onLog = ::appendLog,
                    isCancelled = { synchronized(stateLock) { gen != operationGen } },
                )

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
        val proc: FeatherDshProcess?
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
        val proc: FeatherDshProcess?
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
                FeatherRuntimeDownloader.deleteRecursivelySafely(FeatherRuntimeDownloader.runtimeDir(app))
                FeatherRuntimeDownloader.deleteRecursivelySafely(File(app.cacheDir, "proot-tmp"))
                prefs.edit()
                    .remove(KEY_DIRECT_FAILED_VERSION)
                    .remove(KEY_TAWC_FAILED_VERSION)
                    .apply()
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
        val rootfs = FeatherRuntimeDownloader.rootfsDir(app)
        val currentVer = FeatherRuntimeDownloader.installedVersion(app)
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
            cached ?: FeatherRuntimeDownloader.loadInstalledManifest(app)?.also { loaded ->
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
        FeatherRuntimeDownloader.refreshResolvConf(app, rootfs)

        var currentDirectFailed = prefs.getString(KEY_DIRECT_FAILED_VERSION, null) == manifest.runtimeVersion
        var currentTawcFailed = prefs.getString(KEY_TAWC_FAILED_VERSION, null) == manifest.runtimeVersion

        val listener = object : FeatherDshProcess.Listener {
            override fun onLog(redactedLine: String) {
                appendRedactedLog(redactedLine)
            }

            override fun onReady(source: FeatherDshProcess, baseUrl: String, token: String) {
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
                FeatherDshService.updateNotification(app)
                broadcastStatus()
            }

            override fun onExit(source: FeatherDshProcess, exitCode: Int, expected: Boolean, readySeen: Boolean) {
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
                                prefs.edit().putString(KEY_DIRECT_FAILED_VERSION, manifest.runtimeVersion).apply()
                                appendLog("[feather] direct launch exited before ready (code $exitCode); falling back")
                            }
                            FeatherLaunch.LaunchMethod.TAWCROOT -> {
                                prefs.edit().putString(KEY_TAWC_FAILED_VERSION, manifest.runtimeVersion).apply()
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
            val plannedMethod = FeatherLaunch.selectMethod(
                rootfs = rootfs,
                abi = manifest.abi,
                nativeLibraryDir = app.applicationInfo.nativeLibraryDir,
                apiLevel = Build.VERSION.SDK_INT,
                directFailed = currentDirectFailed,
                tawcFailed = currentTawcFailed,
            )

            val proc = FeatherDshProcess(
                context = app,
                manifest = manifest,
                rootfs = rootfs,
                totalMemoryBytes = totalMemoryBytes,
                lowRamDevice = lowRamDevice,
                listener = listener,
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
                    val editor = prefs.edit()
                    when (failedMethod) {
                        FeatherLaunch.LaunchMethod.DIRECT -> {
                            currentDirectFailed = true
                            editor.putString(KEY_DIRECT_FAILED_VERSION, manifest.runtimeVersion)
                            appendLog("[feather] direct launch failed ($msg); falling back")
                        }
                        FeatherLaunch.LaunchMethod.TAWCROOT -> {
                            if (plannedMethod == FeatherLaunch.LaunchMethod.DIRECT && !currentDirectFailed) {
                                currentDirectFailed = true
                                editor.putString(KEY_DIRECT_FAILED_VERSION, manifest.runtimeVersion)
                            }
                            currentTawcFailed = true
                            editor.putString(KEY_TAWC_FAILED_VERSION, manifest.runtimeVersion)
                            appendLog("[feather] tawcroot launch failed ($msg); falling back to proot")
                        }
                        FeatherLaunch.LaunchMethod.PROOT -> Unit
                    }
                    editor.apply()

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
        val ver = FeatherRuntimeDownloader.installedVersion(app)
        if (ver == null) {
            installedVersion = null
            cachedManifest = null
            dshVersion = null
            return false
        }
        val versionChanged = installedVersion != ver
        val manifest = if (versionChanged || cachedManifest == null || cachedManifest?.runtimeVersion != ver) {
            FeatherRuntimeDownloader.loadInstalledManifest(app)
        } else {
            cachedManifest
        }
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
        FeatherDshService.startForegroundEngine(app, statusText)
        true
    }

    private fun stopForegroundIfCurrent(gen: Int) {
        synchronized(stateLock) {
            if (gen == operationGen) {
                FeatherDshService.stopForegroundEngine(app)
            }
        }
    }

    private fun postMain(action: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            action()
        } else {
            mainHandler.post(action)
        }
    }

    private fun broadcastStatus() {
        val snapshot = status()
        postMain {
            val targets = synchronized(listenersLock) { listeners.toList() }
            for (target in targets) {
                runCatching { target.onStatus(snapshot) }
            }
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
        private const val KEY_DIRECT_FAILED_VERSION = "direct_failed_version"
        private const val KEY_TAWC_FAILED_VERSION = "tawc_failed_version"
        private const val NOTIF_PROGRESS_STEP_PCT = 5
        private const val NOTIF_PROGRESS_INTERVAL_MS = 2_000L
        private val COMPILE_CACHE_SEGMENTS = listOf("root", ".cache", "node-compile-cache")

        internal data class DirectoryStats(val bytes: Long, val files: Int) {
            companion object {
                val EMPTY = DirectoryStats(0L, 0)
            }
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
