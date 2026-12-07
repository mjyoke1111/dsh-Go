package io.github.mjyoke1111.dsh_feather.runtime

import android.content.Context
import android.os.Build
import android.os.Process as AndroidProcess
import android.system.ErrnoException
import android.system.Os
import java.io.BufferedReader
import java.io.File
import java.net.InetSocketAddress
import java.net.Socket
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.NoSuchFileException
import java.util.TimeZone
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong
import kotlin.concurrent.thread

/**
 * Redacts launch tokens, API keys (`sk-...`, provider tokens), Bearer/Basic headers,
 * PEM private key bodies, and sensitive `KEY=VALUE` pairs before lines enter logs.
 */
internal class FeatherLogRedactor {
    private var privateKeyLines = 0

    fun redactLine(raw: String): String {
        if (privateKeyLines >= MAX_PRIVATE_KEY_LINES) privateKeyLines = 0
        val stripped = stripAnsi(raw)
        val pemSafe = maskPemStream(stripped)
        return redactStateless(pemSafe)
    }

    private fun maskPemStream(text: String): String {
        if (privateKeyLines == 0 && !text.contains("PRIVATE KEY")) return text
        val out = StringBuilder()
        var at = 0
        while (at < text.length || privateKeyLines != 0) {
            if (privateKeyLines != 0) {
                val end = KEY_END.find(text, at)
                if (end == null) {
                    privateKeyLines++
                    return out.append(MARK).toString()
                }
                if (end.range.first > at) out.append(MARK)
                out.append(end.value)
                at = end.range.last + 1
                privateKeyLines = 0
            } else {
                val begin = KEY_BEGIN.find(text, at)
                if (begin == null) {
                    return if (at == 0) text else out.append(text.substring(at)).toString()
                }
                out.append(text, at, begin.range.first)
                val end = KEY_END.find(text, begin.range.last + 1)
                if (end == null) {
                    privateKeyLines = 1
                    return out.append(begin.value).toString()
                }
                out.append(MARK)
                at = end.range.last + 1
            }
        }
        return out.toString()
    }

    companion object {
        private const val MARK = "•••"
        private const val MAX_PRIVATE_KEY_LINES = 128
        private const val MAX_LINE_LENGTH = 2000
        private const val MAX_PRE_REDACT_LENGTH = 16 * 1024

        private val ANSI = Regex("""\x1B\[[0-9;?]*[ -/]*[@-~]""")

        internal fun stripAnsi(raw: String): String =
            if (raw.indexOf('\u001B') >= 0) ANSI.replace(raw, "") else raw
        private val KEY_BEGIN = Regex("""-----BEGIN [A-Z0-9 ]{0,40}PRIVATE KEY-----""")
        private val KEY_END = Regex("""-----END [A-Z0-9 ]{0,40}PRIVATE KEY-----""")
        private val TOKEN_QUERY = Regex(
            """(?<![A-Za-z0-9_.-])((?:[A-Za-z0-9_.-]*[_.-])?token)=[A-Za-z0-9._~%:+/=-]+""",
            RegexOption.IGNORE_CASE,
        )
        private val SK_AND_PROVIDERS = Regex(
            """(?<![A-Za-z0-9_])(?:sk-[A-Za-z0-9_-]{12,}|glpat-[A-Za-z0-9_-]{20,}|gh[pousr]_[A-Za-z0-9]{36,}|github_pat_[A-Za-z0-9_]{22,}|npm_[A-Za-z0-9]{36,}|hf_[A-Za-z0-9]{30,}|AIza[A-Za-z0-9_-]{35}|(?:AKIA|ASIA)[A-Z0-9]{16}(?![A-Za-z0-9_])|eyJ[A-Za-z0-9_-]{8,2048}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,})""",
        )
        private val AUTH_HEADER = Regex(
            """(?<![A-Za-z0-9_])(Bearer|Basic)\s+(?!•)[A-Za-z0-9._~+/=-]+""",
            RegexOption.IGNORE_CASE,
        )
        private val JSON_TOKEN = Regex(
            """(["'](?:[A-Za-z0-9_.-]*[_.-])?token["']\s*:\s*["'])(?!•)([^"'\s]+)(["'])""",
            RegexOption.IGNORE_CASE,
        )
        private val DSH_AUTH_COOKIE = Regex(
            """(?<![A-Za-z0-9_])(dsh-auth-[A-Za-z0-9_-]*=)(?!•)([^;\s"',]+)|(?<![A-Za-z0-9_])((?:Set-)?Cookie\s*:\s*dsh-auth-)(?!•)([^;\s"',=]+)(?=[;\s"',]|$)""",
            RegexOption.IGNORE_CASE,
        )
        private val SECRET_ASSIGN = Regex(
            """(?<![A-Za-z0-9_])([A-Za-z0-9_.-]*(?:api[_-]?key|apikey|access[_-]?key|private[_-]?key|secret|passw(?:or)?d|authorization|(?:access|auth|refresh|session|api|id|bearer|csrf)[_-]?token)[A-Za-z0-9_.-]*)(["']?\s*[:=]\s*["']?)(?!•)([^\s"',;&}\]]+)""",
            RegexOption.IGNORE_CASE,
        )
        private val URL_PASSWORD = Regex("""(?<![A-Za-z0-9_])([a-z][a-z0-9+.-]{1,15}://[^\s/:@?#]{1,128}:)([^\s/@?#]+)@""")

        private fun mayContainProviderToken(text: String): Boolean =
            text.contains("sk-") ||
                text.contains("glpat-") ||
                text.contains("github_pat_") ||
                text.contains("npm_") ||
                text.contains("hf_") ||
                text.contains("AIza") ||
                text.contains("AKIA") ||
                text.contains("ASIA") ||
                text.contains("eyJ") ||
                (
                    text.contains("gh") && (
                        text.contains("ghp_") ||
                            text.contains("gho_") ||
                            text.contains("ghu_") ||
                            text.contains("ghs_") ||
                            text.contains("ghr_")
                        )
                    )

        fun redactStateless(raw: String): String {
            var text = stripAnsi(raw)
            val wasPreTruncated = text.length > MAX_PRE_REDACT_LENGTH
            if (wasPreTruncated) {
                text = text.substring(0, MAX_PRE_REDACT_LENGTH)
            }
            if (text.indexOf('=') >= 0 && text.contains("token", ignoreCase = true)) {
                text = TOKEN_QUERY.replace(text) { "${it.groupValues[1]}=$MARK" }
            }
            if (text.indexOf(':') >= 0 && text.contains("token", ignoreCase = true)) {
                text = JSON_TOKEN.replace(text) { "${it.groupValues[1]}$MARK${it.groupValues[3]}" }
            }
            if (text.contains("dsh-auth-", ignoreCase = true)) {
                text = DSH_AUTH_COOKIE.replace(text) { m ->
                    if (m.groupValues[1].isNotEmpty()) "${m.groupValues[1]}$MARK"
                    else "${m.groupValues[3]}$MARK"
                }
            }
            if (mayContainProviderToken(text)) {
                text = SK_AND_PROVIDERS.replace(text) { m ->
                    val value = m.value
                    when {
                        value.startsWith("sk-") -> "sk-$MARK"
                        else -> MARK
                    }
                }
            }
            if ((text.indexOf(' ') >= 0 || text.indexOf('\t') >= 0) &&
                (text.contains("bearer", ignoreCase = true) || text.contains("basic", ignoreCase = true))
            ) {
                text = AUTH_HEADER.replace(text) { "${it.groupValues[1]} $MARK" }
            }
            if (text.contains("://") && text.indexOf('@') >= 0) {
                text = URL_PASSWORD.replace(text) { "${it.groupValues[1]}$MARK@" }
            }
            if ((text.indexOf('=') >= 0 || text.indexOf(':') >= 0) &&
                (
                    text.contains("key", ignoreCase = true) ||
                        text.contains("secret", ignoreCase = true) ||
                        text.contains("pass", ignoreCase = true) ||
                        text.contains("auth", ignoreCase = true) ||
                        text.contains("token", ignoreCase = true)
                    )
            ) {
                text = SECRET_ASSIGN.replace(text) { "${it.groupValues[1]}${it.groupValues[2]}$MARK" }
            }
            if (text.length > MAX_LINE_LENGTH) {
                text = text.substring(0, MAX_LINE_LENGTH) + "…"
            } else if (wasPreTruncated && !text.endsWith("…")) {
                text += "…"
            }
            return text
        }
    }
}

/**
 * Spawns and manages a single local `dsh web` process via [FeatherLaunch],
 * applies [PerformanceRules] V8 heap caps, parses the ready URL + launch token,
 * maintains a 500-line redacted ring buffer, and handles graceful shutdown.
 */
class FeatherDshProcess internal constructor(
    private val manifest: FeatherManifest,
    private val rootfs: File,
    private val totalMemoryBytes: Long?,
    private val lowRamDevice: Boolean,
    private val listener: Listener,
    private val prootTmpDirProvider: () -> File,
    private val launchPlanner: (
        guestEnv: Map<String, String>,
        port: Int,
        directFailed: Boolean,
        tawcFailed: Boolean,
        onLog: (String) -> Unit,
    ) -> FeatherLaunch.LaunchPlan,
    private val procOps: ProcOps = DefaultProcOps,
    private val tokenTimeoutMs: Long = TOKEN_TIMEOUT_MS,
    private val portReadyTimeoutMs: Long = PORT_READY_TIMEOUT_MS,
    private val gracefulStopTimeoutMs: Long = GRACEFUL_STOP_TIMEOUT_MS,
    private val prootQuitTimeoutMs: Long = PROOT_QUIT_TIMEOUT_MS,
    private val destroyRetryTimeoutMs: Long = DESTROY_RETRY_TIMEOUT_MS,
    private val reapTimeoutMs: Long = REAP_TIMEOUT_MS,
    private val loopbackProbe: (Int) -> Boolean = Companion::canConnectLoopback,
    private val launchPlannerWithMethod: (
        (
            guestEnv: Map<String, String>,
            port: Int,
            directFailed: Boolean,
            tawcFailed: Boolean,
            preferredMethod: FeatherLaunch.LaunchMethod?,
            onLog: (String) -> Unit,
        ) -> FeatherLaunch.LaunchPlan
    )? = null,
) {
    constructor(
        context: Context,
        manifest: FeatherManifest,
        rootfs: File,
        totalMemoryBytes: Long?,
        lowRamDevice: Boolean,
        listener: Listener,
    ) : this(
        manifest = manifest,
        rootfs = rootfs,
        totalMemoryBytes = totalMemoryBytes,
        lowRamDevice = lowRamDevice,
        listener = listener,
        prootTmpDirProvider = { File(context.cacheDir, "proot-tmp").apply { mkdirs() } },
        launchPlanner = { guestEnv, chosenPort, directFailed, tawcFailed, onLog ->
            val prootTmp = File(context.cacheDir, "proot-tmp").apply { mkdirs() }
            FeatherLaunch.prepareLaunch(
                manifest = manifest,
                rootfs = rootfs,
                nativeLibraryDir = context.applicationInfo.nativeLibraryDir,
                filesDir = context.filesDir,
                prootTmpDir = prootTmp,
                guestEnv = guestEnv,
                port = chosenPort,
                apiLevel = Build.VERSION.SDK_INT,
                directFailed = directFailed,
                tawcFailed = tawcFailed,
                onLog = onLog,
            )
        },
        launchPlannerWithMethod = { guestEnv, chosenPort, directFailed, tawcFailed, preferredMethod, onLog ->
            val prootTmp = File(context.cacheDir, "proot-tmp").apply { mkdirs() }
            FeatherLaunch.prepareLaunch(
                manifest = manifest,
                rootfs = rootfs,
                nativeLibraryDir = context.applicationInfo.nativeLibraryDir,
                filesDir = context.filesDir,
                prootTmpDir = prootTmp,
                guestEnv = guestEnv,
                port = chosenPort,
                apiLevel = Build.VERSION.SDK_INT,
                directFailed = directFailed,
                tawcFailed = tawcFailed,
                onLog = onLog,
                preferredMethod = preferredMethod,
            )
        },
    )

    internal interface ProcOps {
        fun myPid(): Int
        fun myUid(): Int
        fun statUid(pid: Int): Int?
        fun readlink(path: String): String?
        fun kill(pid: Int, signal: Int)
    }

    internal object DefaultProcOps : ProcOps {
        override fun myPid(): Int = try {
            AndroidProcess.myPid()
        } catch (_: Throwable) {
            runCatching {
                Files.readSymbolicLink(File("/proc/self").toPath()).fileName.toString().toInt()
            }.getOrDefault(-1)
        }

        override fun myUid(): Int = try {
            AndroidProcess.myUid()
        } catch (_: Throwable) {
            runCatching {
                Files.getAttribute(File("/proc/self").toPath(), "unix:uid", LinkOption.NOFOLLOW_LINKS) as Int
            }.getOrDefault(-1)
        }

        override fun statUid(pid: Int): Int? = try {
            Os.stat("/proc/$pid").st_uid
        } catch (_: ErrnoException) {
            null
        } catch (_: NoSuchFileException) {
            null
        } catch (_: Throwable) {
            runCatching {
                Files.getAttribute(File("/proc/$pid").toPath(), "unix:uid", LinkOption.NOFOLLOW_LINKS) as? Int
            }.getOrNull()
        }

        override fun readlink(path: String): String? = try {
            Os.readlink(path)
        } catch (_: ErrnoException) {
            null
        } catch (_: Throwable) {
            runCatching { Files.readSymbolicLink(File(path).toPath()).toString() }.getOrNull()
        }

        override fun kill(pid: Int, signal: Int) {
            try {
                Os.kill(pid, signal)
            } catch (_: ErrnoException) {
            } catch (_: Throwable) {
                runCatching {
                    ProcessBuilder("kill", "-$signal", pid.toString()).start().waitFor(1, TimeUnit.SECONDS)
                }
            }
        }
    }

    interface Listener {
        fun onLog(redactedLine: String)
        fun onReady(source: FeatherDshProcess, baseUrl: String, token: String)
        fun onExit(source: FeatherDshProcess, exitCode: Int, expected: Boolean, readySeen: Boolean)
    }

    @Volatile private var process: Process? = null
    @Volatile private var startedPid: Long? = null
    @Volatile private var rootGen: Long = 0L
    @Volatile private var stopping = false
    @Volatile private var expectedExit = false
    @Volatile private var readyReported = false
    @Volatile private var waiter: Thread? = null
    @Volatile private var stopper: Thread? = null
    @Volatile private var stopperFinished: CountDownLatch? = null

    private val canonicalRootPath: String by lazy {
        runCatching { rootfs.canonicalPath }.getOrDefault(rootfs.absolutePath)
    }

    private val startupSignal = CountDownLatch(1)
    private val stopFinishedLatch = CountDownLatch(1)
    private val activeReadyProbes = ConcurrentHashMap.newKeySet<String>()
    private val logLock = Any()
    private val ringBuffer = ArrayDeque<String>(MAX_LOG_LINES)

    @Volatile var launchMethod: FeatherLaunch.LaunchMethod? = null
        private set

    @Volatile var port: Int = FeatherLaunch.DEFAULT_PORT
        private set

    @Volatile var startupError: String? = null
        private set

    val isAlive: Boolean get() = process?.isAlive == true

    fun recentLogs(limit: Int = MAX_LOG_LINES): List<String> = synchronized(logLock) {
        val capped = limit.coerceIn(0, MAX_LOG_LINES)
        if (capped == 0) emptyList()
        else if (ringBuffer.size <= capped) ringBuffer.toList()
        else ringBuffer.toList().takeLast(capped)
    }

    fun start(
        callerEnv: Map<String, String> = emptyMap(),
        directFailed: Boolean = false,
        tawcFailed: Boolean = false,
        preferredMethod: FeatherLaunch.LaunchMethod? = null,
    ) {
        check(process == null) { "FeatherDshProcess already started" }

        val myGen = rootGenerations.computeIfAbsent(canonicalRootPath) { AtomicLong(0L) }.incrementAndGet()
        rootGen = myGen

        // Skip full /proc scan when the previous stop() succeeded cleanly (in-memory or persisted marker)
        // and pidfile is absent.
        val pidFile = File(rootfs, "tmp/dsh-web.pid")
        val cleanStopMarker = cleanStopMarkerFile(rootfs)
        val hadMemoryCleanStop = cleanStoppedRoots.remove(canonicalRootPath)
        val hadDiskCleanStop = Files.isRegularFile(cleanStopMarker.toPath(), LinkOption.NOFOLLOW_LINKS)
        val pidFilePresent = Files.exists(pidFile.toPath(), LinkOption.NOFOLLOW_LINKS)
        if ((!hadMemoryCleanStop && !hadDiskCleanStop) || pidFilePresent) {
            reapOwnedProcesses(myGen)
        }
        pidFile.delete()
        check(!Files.exists(pidFile.toPath(), LinkOption.NOFOLLOW_LINKS)) {
            "Cannot remove stale runtime pid file"
        }

        val prootTmp = prootTmpDirProvider()

        val chosenPort = FeatherLaunch.pickPort()
        port = chosenPort

        val manifestDefaults = PerformanceRules.manifestEnvironment(manifest.launchArgv, manifest.launchEnv)
        val explicitEnv = LinkedHashMap<String, String>().apply {
            put("TZ", TimeZone.getDefault().id)
            putAll(callerEnv)
        }
        val guestEnv = PerformanceRules.engineEnvironment(
            totalMemoryBytes = totalMemoryBytes,
            lowRam = lowRamDevice,
            manifestDefaults = manifestDefaults,
            explicit = explicitEnv,
        )

        val plan = launchPlannerWithMethod?.invoke(
            guestEnv,
            chosenPort,
            directFailed,
            tawcFailed,
            preferredMethod,
            ::recordUnredactedLog,
        ) ?: launchPlanner(guestEnv, chosenPort, directFailed, tawcFailed, ::recordUnredactedLog)
        launchMethod = plan.method

        val builder = ProcessBuilder(plan.argv).directory(plan.cwd)
        builder.environment().apply {
            clear()
            putAll(plan.environment)
        }

        val capMb = PerformanceRules.v8HeapCapMb(totalMemoryBytes, lowRamDevice)
        recordLog("[feather] launch method=${plan.method.wire} port=$chosenPort v8HeapCapMb=$capMb")
        recordLog("[feather] command: ${plan.argv.joinToString(" ") { redactArg(it) }}")

        if (stopping) {
            stopFinishedLatch.countDown()
            listener.onExit(this, 0, expected = true, readySeen = false)
            return
        }

        // Delete clean-stop marker right before spawning so an abrupt crash/kill forces a /proc scan next boot.
        runCatching { Files.deleteIfExists(cleanStopMarker.toPath()) }

        val started = try {
            builder.start()
        } catch (t: Throwable) {
            stopFinishedLatch.countDown()
            throw t
        }
        val childPid = extractProcessPid(started)
        startedPid = childPid
        if (childPid != null) {
            activeProcessPids.add(childPid)
        }
        process = started

        // Defer stale proot temp cleanup off the launch critical path.
        thread(name = "feather-proot-prune", isDaemon = true) {
            val reclaimed = FeatherLaunch.pruneProotTempFiles(prootTmp) { pid -> procUid(pid) == null }
            if (reclaimed > 0) {
                recordLog("[feather] reclaimed $reclaimed stale proot temporary directories")
            }
        }

        val stdoutPump = pump(started.inputStream.bufferedReader(), "stdout")
        val stderrPump = pump(started.errorStream.bufferedReader(), "stderr")

        waiter = thread(name = "feather-dsh-wait", isDaemon = true) {
            var code = -1
            try {
                code = try {
                    started.waitFor()
                } catch (_: InterruptedException) {
                    -1
                }
                startupSignal.countDown()
                try {
                    stdoutPump.join(2_000L)
                    stderrPump.join(2_000L)
                } catch (_: InterruptedException) {
                }
                val activeStopper = synchronized(this) {
                    process = null
                    stopper
                }
                activeStopper?.join()
                if (activeStopper == null) {
                    val reapedCleanly = reapOwnedProcesses(myGen)
                    if (isCurrentRootGeneration(myGen)) {
                        val currentPidFile = File(rootfs, "tmp/dsh-web.pid")
                        currentPidFile.delete()
                        if (reapedCleanly && expectedExit && !Files.exists(currentPidFile.toPath(), LinkOption.NOFOLLOW_LINKS)) {
                            cleanStoppedRoots.add(canonicalRootPath)
                            writeCleanStopMarker(myGen)
                        }
                    }
                }
            } finally {
                if (childPid != null) {
                    activeProcessPids.remove(childPid)
                }
                stopFinishedLatch.countDown()
            }
            listener.onExit(this, code, expectedExit, readyReported)
        }

        thread(name = "feather-dsh-deadline", isDaemon = true) {
            if (startupSignal.await(tokenTimeoutMs, TimeUnit.MILLISECONDS)) return@thread
            synchronized(this) {
                if (process === started && started.isAlive && !readyReported && !stopping) {
                    failStart("Timed out waiting for DSH startup token (${tokenTimeoutMs / 1000}s)")
                }
            }
        }

        if (stopping) stop(expected = expectedExit)
    }

    fun awaitExit(timeoutMs: Long = 0L): Boolean {
        val currentWaiter = waiter
        val currentStopper = stopper
        val currentStopperLatch = stopperFinished
        if (currentWaiter == null && currentStopper == null && process == null) {
            return true
        }
        if (timeoutMs <= 0L) {
            stopFinishedLatch.await()
            currentStopperLatch?.await()
            currentWaiter?.join()
            currentStopper?.join()
            return true
        }
        val deadlineNs = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(timeoutMs)
        fun remainingNs(): Long = (deadlineNs - System.nanoTime()).coerceAtLeast(0L)
        try {
            val rem1 = remainingNs()
            if (rem1 > 0L) stopFinishedLatch.await(rem1, TimeUnit.NANOSECONDS)
            val rem2 = remainingNs()
            if (rem2 > 0L) currentStopperLatch?.await(rem2, TimeUnit.NANOSECONDS)
            val rem3 = TimeUnit.NANOSECONDS.toMillis(remainingNs())
            if (rem3 > 0L) currentStopper?.join(rem3)
            val rem4 = TimeUnit.NANOSECONDS.toMillis(remainingNs())
            if (rem4 > 0L) currentWaiter?.join(rem4)
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
        }
        return stopFinishedLatch.count == 0L &&
            (stopperFinished?.count ?: 0L) == 0L &&
            waiter?.isAlive != true &&
            stopper?.isAlive != true
    }

    @Synchronized
    fun failStart(message: String) {
        if (stopping) {
            stop(expected = false)
            return
        }
        startupError = message
        recordUnredactedLog("[feather] startup failed: $message")
        stop(expected = false)
    }

    @Synchronized
    fun stop(expected: Boolean = true) {
        stopping = true
        startupSignal.countDown()
        if (expected) expectedExit = true
        if (stopper != null) return
        val active = process
        if (active == null) {
            if (waiter == null) {
                stopFinishedLatch.countDown()
            }
            return
        }
        val method = launchMethod
        val myGen = rootGen
        val myChildPid = startedPid
        val latch = CountDownLatch(1)
        stopperFinished = latch

        stopper = thread(name = "feather-dsh-stop", isDaemon = true) {
            try {
                val guestPid = if (active.isAlive && isCurrentRootGeneration(myGen)) readOwnedGuestPid() else null
                if (guestPid != null && isCurrentRootGeneration(myGen)) {
                    runCatching { procOps.kill(guestPid, SIGTERM) }
                }
                if (method != FeatherLaunch.LaunchMethod.PROOT && active.isAlive) {
                    active.destroy()
                }
                if (!waitExit(active, gracefulStopTimeoutMs)) {
                    if (method == FeatherLaunch.LaunchMethod.PROOT) {
                        // PRoot ignores SIGTERM; SIGQUIT makes it tear down tracees cleanly.
                        if (isCurrentRootGeneration(myGen)) {
                            findOwnedProotPids(myChildPid).forEach { pid ->
                                if (isCurrentRootGeneration(myGen)) {
                                    runCatching { procOps.kill(pid, SIGQUIT) }
                                }
                            }
                        }
                        waitExit(active, prootQuitTimeoutMs)
                    } else if (active.isAlive) {
                        active.destroy()
                        waitExit(active, destroyRetryTimeoutMs)
                    }
                }
            } finally {
                try {
                    if (active.isAlive) active.destroyForcibly()
                } finally {
                    val reapedCleanly = reapOwnedProcesses(myGen)
                    runCatching { active.waitFor() }
                    if (isCurrentRootGeneration(myGen)) {
                        val pidFile = File(rootfs, "tmp/dsh-web.pid")
                        pidFile.delete()
                        if (reapedCleanly && !active.isAlive && !Files.exists(pidFile.toPath(), LinkOption.NOFOLLOW_LINKS)) {
                            cleanStoppedRoots.add(canonicalRootPath)
                            writeCleanStopMarker(myGen)
                        }
                    }
                    if (myChildPid != null) {
                        activeProcessPids.remove(myChildPid)
                    }
                    latch.countDown()
                    if (waiter == null) {
                        stopFinishedLatch.countDown()
                    }
                }
            }
        }
    }

    private fun pump(reader: BufferedReader, streamName: String): Thread =
        thread(name = "feather-dsh-$streamName", isDaemon = true) {
            val redactor = FeatherLogRedactor()
            try {
                reader.useLines { lines ->
                    lines.forEach { rawLine ->
                        recordLog(redactor.redactLine(rawLine))
                        if (!readyReported) detectReadyToken(rawLine)
                    }
                }
            } catch (_: Exception) {
            }
        }

    private fun detectReadyToken(rawLine: String) {
        if (readyReported || stopping) return
        val cleanLine = FeatherLogRedactor.stripAnsi(rawLine)
        val match = TOKEN_URL.find(cleanLine) ?: return
        val parsedPort = match.groupValues[1].toIntOrNull()?.takeIf { it in 1..65535 } ?: port
        val token = match.groupValues[2]
        if (token.isEmpty()) return

        val probeKey = "$parsedPort:$token"
        if (activeReadyProbes.size >= MAX_READY_PROBES || !activeReadyProbes.add(probeKey)) return

        val baseUrl = "http://127.0.0.1:$parsedPort"
        val currentProc = process ?: run {
            activeReadyProbes.remove(probeKey)
            return
        }

        // Probe loopback asynchronously outside @Synchronized so stdout never stalls and
        // listener.onReady() cannot invert locks with FeatherRuntimeController.stateLock.
        // Only latch readyReported after connect succeeds so non-listening decoy URLs never
        // suppress the real listening URL.
        thread(name = "feather-dsh-ready-$parsedPort", isDaemon = true) {
            try {
                val deadlineNanos = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(portReadyTimeoutMs)
                var delayMs = 5L
                while (deadlineNanos - System.nanoTime() > 0L && !stopping && !readyReported && currentProc.isAlive) {
                    if (loopbackProbe(parsedPort)) {
                        val shouldNotify = synchronized(this@FeatherDshProcess) {
                            if (stopping || readyReported || process !== currentProc) {
                                false
                            } else {
                                readyReported = true
                                port = parsedPort
                                startupSignal.countDown()
                                true
                            }
                        }
                        if (shouldNotify) {
                            listener.onReady(this@FeatherDshProcess, baseUrl, token)
                        }
                        return@thread
                    }
                    try {
                        Thread.sleep(delayMs)
                    } catch (_: InterruptedException) {
                        Thread.currentThread().interrupt()
                        break
                    }
                    delayMs = minOf(delayMs * 2L, 80L)
                }
                activeReadyProbes.remove(probeKey)
                if (!stopping && !readyReported && process === currentProc && currentProc.isAlive &&
                    activeReadyProbes.isEmpty()
                ) {
                    failStart("Startup token received but 127.0.0.1:$parsedPort did not accept connections")
                }
            } finally {
                activeReadyProbes.remove(probeKey)
            }
        }
    }

    private fun recordUnredactedLog(rawLine: String) {
        recordLog(FeatherLogRedactor.redactStateless(rawLine))
    }

    private fun recordLog(redactedLine: String) {
        synchronized(logLock) {
            if (ringBuffer.size >= MAX_LOG_LINES) ringBuffer.removeFirst()
            ringBuffer.addLast(redactedLine)
        }
        listener.onLog(redactedLine)
    }

    private fun waitExit(p: Process, millis: Long): Boolean = try {
        p.waitFor(millis, TimeUnit.MILLISECONDS)
    } catch (_: InterruptedException) {
        Thread.currentThread().interrupt()
        !p.isAlive
    }

    private fun isCurrentRootGeneration(expectedGen: Long): Boolean =
        expectedGen == 0L || rootGenerations[canonicalRootPath]?.get() == expectedGen

    private fun writeCleanStopMarker(expectedGen: Long) {
        if (!isCurrentRootGeneration(expectedGen)) return
        runCatching {
            val tmpDir = File(rootfs, "tmp")
            val tmpPath = tmpDir.toPath()
            if (Files.isSymbolicLink(tmpPath) || !Files.isDirectory(tmpPath, LinkOption.NOFOLLOW_LINKS)) {
                return
            }
            val marker = cleanStopMarkerFile(rootfs)
            val markerPath = marker.toPath()
            if (Files.isSymbolicLink(markerPath)) {
                Files.deleteIfExists(markerPath)
            }
            marker.writeText("v1\n", Charsets.UTF_8)
            if (!isCurrentRootGeneration(expectedGen)) {
                Files.deleteIfExists(markerPath)
            }
        }
    }

    private fun readOwnedGuestPid(): Int? = runCatching {
        val pid = File(rootfs, "tmp/dsh-web.pid").takeIf { it.isFile }?.readText(Charsets.UTF_8)?.trim()?.toIntOrNull()
            ?: return@runCatching null
        if (pid == procOps.myPid()) return@runCatching null
        val myChild = startedPid
        if (pid.toLong() != myChild && activeProcessPids.contains(pid.toLong())) return@runCatching null
        if (procUid(pid) != procOps.myUid()) return@runCatching null
        val cmdline = readProcBytes(pid, "cmdline") ?: return@runCatching null
        if (cmdline.contains("node") || cmdline.contains("dsh")) pid else null
    }.getOrNull()

    private fun findOwnedProotPids(selfChildPid: Long?): List<Int> {
        val myUid = procOps.myUid()
        val myPid = procOps.myPid()
        if (myUid < 0 || myPid < 0) return emptyList()
        val canonicalRoot = canonicalRootPath
        val entries = File("/proc").list() ?: return emptyList()
        val matched = ArrayList<Int>()
        for (name in entries) {
            val pid = parsePositivePidAscii(name)
            if (pid < 0) continue
            if (pid == myPid) continue
            if (pid.toLong() != selfChildPid && activeProcessPids.contains(pid.toLong())) continue
            if (procUid(pid) != myUid) continue
            val cmd = readProcBytes(pid, "cmdline") ?: continue
            if ((cmd.contains("libproot.so") || cmd.contains("proot")) && cmdlineMatchesRoot(cmd, canonicalRoot)) {
                matched += pid
            }
        }
        return matched
    }

    private fun reapOwnedProcesses(expectedGen: Long): Boolean {
        if (!isCurrentRootGeneration(expectedGen)) return false
        val myUid = procOps.myUid()
        val myPid = procOps.myPid()
        if (myUid < 0 || myPid < 0) return true
        val myChildPid = startedPid
        val roots = setOf(rootfs.absolutePath, canonicalRootPath)
        val deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(reapTimeoutMs)
        var first = true
        while (System.nanoTime() < deadline) {
            if (!isCurrentRootGeneration(expectedGen)) return false
            val owned = findOwnedPids(myUid, myPid, roots, myChildPid)
            if (owned.isEmpty()) return true
            for ((pid, isProot) in owned) {
                if (!isCurrentRootGeneration(expectedGen)) return false
                if (pid.toLong() != myChildPid && activeProcessPids.contains(pid.toLong())) continue
                val sig = if (first && isProot) SIGQUIT else SIGKILL
                runCatching { procOps.kill(pid, sig) }
            }
            first = false
            try {
                Thread.sleep(30L)
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
                return false
            }
        }
        return isCurrentRootGeneration(expectedGen) && findOwnedPids(myUid, myPid, roots, myChildPid).isEmpty()
    }

    private fun findOwnedPids(
        myUid: Int,
        myPid: Int,
        roots: Set<String>,
        selfChildPid: Long?,
    ): List<Pair<Int, Boolean>> {
        val procNames = File("/proc").list() ?: return emptyList()
        val found = ArrayList<Pair<Int, Boolean>>()
        for (name in procNames) {
            val pid = parsePositivePidAscii(name)
            if (pid < 0) continue
            if (pid == myPid) continue
            if (pid.toLong() != selfChildPid && activeProcessPids.contains(pid.toLong())) continue
            if (procUid(pid) != myUid) continue
            val stat = readProcBytes(pid, "stat") ?: continue
            val stateChar = stat.substringAfterLast(") ", "").firstOrNull()
            if (stateChar == 'Z' || stateChar == 'X') continue
            val cmd = readProcBytes(pid, "cmdline").orEmpty()
            val env = readProcBytes(pid, "environ").orEmpty()
            val cwd = procOps.readlink("/proc/$pid/cwd").orEmpty()
            val matchesRoot = roots.any { root ->
                cmdlineMatchesRoot(cmd, root) ||
                    environMatchesRoot(env, root) ||
                    cwd == root ||
                    cwd.startsWith("$root/")
            }
            if (matchesRoot) {
                val isProot = cmd.contains("libproot.so") || cmd.substringBefore('\u0000').endsWith("/proot")
                found += pid to isProot
            }
        }
        return found
    }

    private fun procUid(pid: Int): Int? = procOps.statUid(pid)

    private fun readProcBytes(pid: Int, name: String): String? = runCatching {
        Files.readAllBytes(File("/proc/$pid/$name").toPath()).toString(Charsets.UTF_8)
    }.getOrNull()

    private fun redactArg(arg: String): String {
        val eq = arg.indexOf('=')
        if (eq <= 0) return FeatherLogRedactor.redactStateless(arg)
        val key = arg.substring(0, eq)
        return if (SECRET_ARG_KEY.containsMatchIn(key)) "$key=•••" else FeatherLogRedactor.redactStateless(arg)
    }

    companion object {
        const val MAX_LOG_LINES = 500
        internal const val CLEAN_STOP_MARKER_NAME = ".dsh-clean-stop"
        private const val TOKEN_TIMEOUT_MS = 180_000L
        private const val PORT_READY_TIMEOUT_MS = 90_000L
        private const val GRACEFUL_STOP_TIMEOUT_MS = 5_000L
        private const val PROOT_QUIT_TIMEOUT_MS = 2_000L
        private const val DESTROY_RETRY_TIMEOUT_MS = 1_500L
        private const val REAP_TIMEOUT_MS = 1_500L
        private const val MAX_READY_PROBES = 16
        private const val SIGQUIT = 3
        private const val SIGKILL = 9
        private const val SIGTERM = 15

        private val cleanStoppedRoots = ConcurrentHashMap.newKeySet<String>()
        private val rootGenerations = ConcurrentHashMap<String, AtomicLong>()
        private val activeProcessPids = ConcurrentHashMap.newKeySet<Long>()

        private val TOKEN_URL = Regex("""https?://(?:127\.0\.0\.1|localhost):(\d+)[^\s'"]*[?&#]token=([A-Za-z0-9._~%-]+)""")
        private val SECRET_ARG_KEY = Regex("(?i)(key|token|secret|password)")

        internal fun cleanStopMarkerFile(rootfs: File): File = File(rootfs, "tmp/$CLEAN_STOP_MARKER_NAME")

        internal fun clearCleanStoppedRootsForTest() {
            cleanStoppedRoots.clear()
        }

        internal fun parsePositivePidAscii(name: String): Int {
            val len = name.length
            if (len == 0 || len > 9) return -1
            var value = 0
            for (i in 0 until len) {
                val d = name[i] - '0'
                if (d < 0 || d > 9) return -1
                value = value * 10 + d
            }
            return if (value > 0) value else -1
        }

        private fun extractProcessPid(process: Process): Long? = runCatching {
            Process::class.java.getMethod("pid").invoke(process) as? Long
        }.getOrNull()

        /**
         * Matches [root] inside a NUL-delimited `/proc/<pid>/cmdline` strictly on path
         * boundaries so `.../rootfs` never falsely matches `.../rootfs.old` or `.../rootfs2`.
         */
        internal fun cmdlineMatchesRoot(cmdline: String, root: String): Boolean {
            if (root.isEmpty() || cmdline.isEmpty()) return false
            val trimmedRoot = root.trimEnd('/').ifEmpty { "/" }
            var from = 0
            while (true) {
                val idx = cmdline.indexOf(trimmedRoot, from)
                if (idx < 0) return false
                val beforeOk = idx == 0 || isCmdBoundaryBefore(cmdline[idx - 1])
                val afterIdx = idx + trimmedRoot.length
                val afterOk = afterIdx == cmdline.length || isCmdBoundaryAfter(cmdline[afterIdx])
                if (beforeOk && afterOk) return true
                from = idx + 1
            }
        }

        internal fun environMatchesRoot(environ: String, root: String): Boolean {
            if (root.isEmpty() || environ.isEmpty()) return false
            val target = "DSH_GO_RUNTIME_ROOT=${root.trimEnd('/').ifEmpty { "/" }}"
            var start = 0
            while (start < environ.length) {
                val nul = environ.indexOf('\u0000', start)
                val end = if (nul < 0) environ.length else nul
                if (end - start == target.length && environ.regionMatches(start, target, 0, target.length)) {
                    return true
                }
                if (nul < 0) break
                start = nul + 1
            }
            return false
        }

        private fun isCmdBoundaryBefore(c: Char): Boolean =
            c == '\u0000' || c == '=' || c == ':' || c == '\'' || c == '"' ||
                c == ' ' || c == '\t' || c == '\n' || c == ';' || c == ','

        private fun isCmdBoundaryAfter(c: Char): Boolean =
            c == '/' || c == '\u0000' || c == ':' || c == '\'' || c == '"' ||
                c == ' ' || c == '\t' || c == '\n' || c == ';' || c == ','

        fun canConnectLoopback(port: Int): Boolean = try {
            Socket().use { socket ->
                socket.connect(InetSocketAddress("127.0.0.1", port), 250)
                true
            }
        } catch (_: Exception) {
            false
        }
    }
}
