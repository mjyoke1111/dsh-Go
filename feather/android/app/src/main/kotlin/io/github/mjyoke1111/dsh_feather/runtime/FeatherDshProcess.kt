package io.github.mjyoke1111.dsh_feather.runtime

import android.content.Context
import android.os.Build
import android.os.Process as AndroidProcess
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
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
import kotlin.concurrent.thread

/**
 * Redacts launch tokens, API keys (`sk-...`, provider tokens), Bearer/Basic headers,
 * PEM private key bodies, and sensitive `KEY=VALUE` pairs before lines enter logs.
 */
internal class FeatherLogRedactor {
    private var privateKeyLines = 0

    fun redactLine(raw: String): String {
        if (privateKeyLines >= MAX_PRIVATE_KEY_LINES) privateKeyLines = 0
        val stripped = if (raw.indexOf('\u001B') >= 0) ANSI.replace(raw, "") else raw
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

        private val ANSI = Regex("""\x1B\[[0-9;?]*[ -/]*[@-~]""")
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

        fun redactStateless(raw: String): String {
            var text = if (raw.indexOf('\u001B') >= 0) ANSI.replace(raw, "") else raw
            if (text.length > MAX_LINE_LENGTH) {
                text = text.substring(0, MAX_LINE_LENGTH) + "…"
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
            if (text.indexOf('-') >= 0 ||
                text.indexOf('_') >= 0 ||
                text.contains("AIza") ||
                text.contains("AKIA") ||
                text.contains("ASIA") ||
                text.contains("eyJ")
            ) {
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
            return text
        }
    }
}

/**
 * Spawns and manages a single local `dsh web` process via [FeatherLaunch],
 * applies [PerformanceRules] V8 heap caps, parses the ready URL + launch token,
 * maintains a 500-line redacted ring buffer, and handles graceful shutdown.
 */
class FeatherDshProcess(
    private val context: Context,
    private val manifest: FeatherManifest,
    private val rootfs: File,
    private val totalMemoryBytes: Long?,
    private val lowRamDevice: Boolean,
    private val listener: Listener,
) {
    interface Listener {
        fun onLog(redactedLine: String)
        fun onReady(source: FeatherDshProcess, baseUrl: String, token: String)
        fun onExit(source: FeatherDshProcess, exitCode: Int, expected: Boolean, readySeen: Boolean)
    }

    @Volatile private var process: Process? = null
    @Volatile private var stopping = false
    @Volatile private var expectedExit = false
    @Volatile private var readyReported = false
    @Volatile private var readyProbeStarted = false
    @Volatile private var waiter: Thread? = null
    @Volatile private var stopper: Thread? = null

    private val canonicalRootPath: String by lazy {
        runCatching { rootfs.canonicalPath }.getOrDefault(rootfs.absolutePath)
    }

    private val startupSignal = CountDownLatch(1)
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
    ) {
        check(process == null) { "FeatherDshProcess already started" }

        // Skip full /proc scan when the previous stop() succeeded cleanly and pidfile is absent.
        val pidFile = File(rootfs, "tmp/dsh-web.pid")
        val hadCleanStop = cleanStoppedRoots.remove(canonicalRootPath)
        val pidFilePresent = Files.exists(pidFile.toPath(), LinkOption.NOFOLLOW_LINKS)
        if (!hadCleanStop || pidFilePresent) {
            reapOwnedProcesses()
        }
        pidFile.delete()
        check(!Files.exists(pidFile.toPath(), LinkOption.NOFOLLOW_LINKS)) {
            "Cannot remove stale runtime pid file"
        }

        val prootTmp = File(context.cacheDir, "proot-tmp").apply { mkdirs() }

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

        val plan = FeatherLaunch.prepareLaunch(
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
            onLog = ::recordUnredactedLog,
        )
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
            listener.onExit(this, 0, expected = true, readySeen = false)
            return
        }

        val started = builder.start()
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
            val code = try {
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
                val reapedCleanly = reapOwnedProcesses()
                val pidFile = File(rootfs, "tmp/dsh-web.pid")
                pidFile.delete()
                if (reapedCleanly && expectedExit && !Files.exists(pidFile.toPath(), LinkOption.NOFOLLOW_LINKS)) {
                    cleanStoppedRoots.add(canonicalRootPath)
                }
            }
            listener.onExit(this, code, expectedExit, readyReported)
        }

        thread(name = "feather-dsh-deadline", isDaemon = true) {
            if (startupSignal.await(TOKEN_TIMEOUT_MS, TimeUnit.MILLISECONDS)) return@thread
            synchronized(this) {
                if (process === started && started.isAlive && !readyReported && !stopping) {
                    failStart("Timed out waiting for DSH startup token (${TOKEN_TIMEOUT_MS / 1000}s)")
                }
            }
        }

        if (stopping) stop(expected = expectedExit)
    }

    fun awaitExit(timeoutMs: Long = 0L): Boolean {
        val target = waiter ?: stopper
        target?.join(timeoutMs)
        return target?.isAlive != true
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
        val active = process ?: return
        val method = launchMethod

        stopper = thread(name = "feather-dsh-stop", isDaemon = true) {
            try {
                val guestPid = if (active.isAlive) readOwnedGuestPid() else null
                if (guestPid != null) {
                    runCatching { Os.kill(guestPid, OsConstants.SIGTERM) }
                }
                if (method != FeatherLaunch.LaunchMethod.PROOT && active.isAlive) {
                    active.destroy()
                }
                if (!waitExit(active, 5_000L)) {
                    if (method == FeatherLaunch.LaunchMethod.PROOT) {
                        // PRoot ignores SIGTERM; SIGQUIT makes it tear down tracees cleanly.
                        findOwnedProotPids().forEach { pid ->
                            runCatching { Os.kill(pid, OsConstants.SIGQUIT) }
                        }
                        waitExit(active, 2_000L)
                    } else if (active.isAlive) {
                        active.destroy()
                        waitExit(active, 1_500L)
                    }
                }
            } finally {
                try {
                    if (active.isAlive) active.destroyForcibly()
                } finally {
                    val reapedCleanly = reapOwnedProcesses()
                    runCatching { active.waitFor() }
                    val pidFile = File(rootfs, "tmp/dsh-web.pid")
                    pidFile.delete()
                    if (reapedCleanly && !active.isAlive && !Files.exists(pidFile.toPath(), LinkOption.NOFOLLOW_LINKS)) {
                        cleanStoppedRoots.add(canonicalRootPath)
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
                        if (!readyProbeStarted && !readyReported) detectReadyToken(rawLine)
                        recordLog(redactor.redactLine(rawLine))
                    }
                }
            } catch (_: Exception) {
            }
        }

    @Synchronized
    private fun detectReadyToken(rawLine: String) {
        if (readyReported || readyProbeStarted || stopping) return
        val cleanLine = if (rawLine.indexOf('\u001B') >= 0) ANSI_ESCAPE.replace(rawLine, "") else rawLine
        val match = TOKEN_URL.find(cleanLine) ?: return
        val parsedPort = match.groupValues[1].toIntOrNull()?.takeIf { it in 1..65535 } ?: port
        val token = match.groupValues[2]
        if (token.isEmpty()) return

        readyProbeStarted = true
        port = parsedPort
        val baseUrl = "http://127.0.0.1:$parsedPort"

        // Probe loopback inline once before spawning a polling thread; only mark ready after connect succeeds
        // so premature crashes still trigger direct -> tawcroot -> proot fallback.
        if (canConnectLoopback(parsedPort)) {
            readyReported = true
            startupSignal.countDown()
            listener.onReady(this, baseUrl, token)
            return
        }

        thread(name = "feather-dsh-ready", isDaemon = true) {
            val deadline = System.currentTimeMillis() + PORT_READY_TIMEOUT_MS
            var delayMs = 15L
            while (System.currentTimeMillis() < deadline && !stopping && process?.isAlive == true) {
                if (canConnectLoopback(parsedPort)) {
                    val shouldNotify = synchronized(this@FeatherDshProcess) {
                        if (stopping || readyReported) {
                            false
                        } else {
                            readyReported = true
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
                delayMs = minOf(delayMs * 2L, 100L)
            }
            if (!stopping && process?.isAlive == true && !readyReported) {
                failStart("Startup token received but 127.0.0.1:$parsedPort did not accept connections")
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

    private fun readOwnedGuestPid(): Int? = runCatching {
        val pid = File(rootfs, "tmp/dsh-web.pid").takeIf { it.isFile }?.readText(Charsets.UTF_8)?.trim()?.toIntOrNull()
            ?: return@runCatching null
        if (pid == AndroidProcess.myPid()) return@runCatching null
        if (procUid(pid) != AndroidProcess.myUid()) return@runCatching null
        val cmdline = readProcBytes(pid, "cmdline") ?: return@runCatching null
        if (cmdline.contains("node") || cmdline.contains("dsh")) pid else null
    }.getOrNull()

    private fun findOwnedProotPids(): List<Int> {
        val myUid = AndroidProcess.myUid()
        val myPid = AndroidProcess.myPid()
        val canonicalRoot = runCatching { rootfs.canonicalPath }.getOrDefault(rootfs.absolutePath)
        val entries = File("/proc").listFiles() ?: return emptyList()
        val matched = ArrayList<Int>()
        for (entry in entries) {
            val pid = entry.name.toIntOrNull() ?: continue
            if (pid == myPid) continue
            if (procUid(pid) != myUid) continue
            val cmd = readProcBytes(pid, "cmdline") ?: continue
            if ((cmd.contains("libproot.so") || cmd.contains("proot")) && cmd.contains(canonicalRoot)) {
                matched += pid
            }
        }
        return matched
    }

    private fun reapOwnedProcesses(): Boolean {
        val myUid = AndroidProcess.myUid()
        val myPid = AndroidProcess.myPid()
        val roots = setOf(rootfs.absolutePath, canonicalRootPath)
        val deadline = System.nanoTime() + 1_500_000_000L
        var first = true
        while (System.nanoTime() < deadline) {
            val owned = findOwnedPids(myUid, myPid, roots)
            if (owned.isEmpty()) return true
            for ((pid, isProot) in owned) {
                val sig = if (first && isProot) OsConstants.SIGQUIT else OsConstants.SIGKILL
                runCatching { Os.kill(pid, sig) }
            }
            first = false
            try {
                Thread.sleep(30L)
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
                return false
            }
        }
        return findOwnedPids(myUid, myPid, roots).isEmpty()
    }

    private fun findOwnedPids(myUid: Int, myPid: Int, roots: Set<String>): List<Pair<Int, Boolean>> {
        val procDirs = File("/proc").listFiles() ?: return emptyList()
        val found = ArrayList<Pair<Int, Boolean>>()
        for (dir in procDirs) {
            val pid = dir.name.toIntOrNull() ?: continue
            if (pid == myPid) continue
            if (procUid(pid) != myUid) continue
            val stat = readProcBytes(pid, "stat") ?: continue
            val stateChar = stat.substringAfterLast(") ", "").firstOrNull()
            if (stateChar == 'Z' || stateChar == 'X') continue
            val cmd = readProcBytes(pid, "cmdline").orEmpty()
            val env = readProcBytes(pid, "environ").orEmpty()
            val cwd = runCatching { Os.readlink("/proc/$pid/cwd") }.getOrNull().orEmpty()
            val matchesRoot = roots.any { root ->
                cmd.contains(root) || env.contains("DSH_GO_RUNTIME_ROOT=$root") || cwd == root || cwd.startsWith("$root/")
            }
            if (matchesRoot) {
                val isProot = cmd.contains("libproot.so") || cmd.substringBefore('\u0000').endsWith("/proot")
                found += pid to isProot
            }
        }
        return found
    }

    private fun procUid(pid: Int): Int? = try {
        Os.stat("/proc/$pid").st_uid
    } catch (e: ErrnoException) {
        if (e.errno == OsConstants.ENOENT || e.errno == OsConstants.ESRCH) null else null
    } catch (_: NoSuchFileException) {
        null
    } catch (_: Exception) {
        null
    }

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
        private const val TOKEN_TIMEOUT_MS = 180_000L
        private const val PORT_READY_TIMEOUT_MS = 90_000L
        private val cleanStoppedRoots = ConcurrentHashMap.newKeySet<String>()

        private val ANSI_ESCAPE = Regex("""\u001B\[[0-9;]*[A-Za-z]""")
        private val TOKEN_URL = Regex("""https?://(?:127\.0\.0\.1|localhost):(\d+)[^\s'"]*[?&#]token=([A-Za-z0-9._~%-]+)""")
        private val SECRET_ARG_KEY = Regex("(?i)(key|token|secret|password)")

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
