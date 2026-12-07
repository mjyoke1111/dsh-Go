package io.github.mjyoke1111.dsh_feather.runtime

import java.io.File
import java.net.InetAddress
import java.net.ServerSocket
import java.nio.file.Files
import java.nio.file.LinkOption
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume
import org.junit.Before
import org.junit.Test

/**
 * Real child-process (`/bin/sh`) + loopback [ServerSocket] tests for [FeatherDshProcess]
 * and [FeatherLogRedactor].
 */
class FeatherDshProcessTest {

    private lateinit var tempDir: File
    private lateinit var rootfs: File
    private lateinit var prootTmp: File

    private val dummyManifest: FeatherManifest = FeatherManifest.parse(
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

    private val linuxProcOps = object : FeatherDshProcess.ProcOps {
        override fun myPid(): Int = runCatching {
            Files.readSymbolicLink(File("/proc/self").toPath()).fileName.toString().toInt()
        }.getOrDefault(-1)

        override fun myUid(): Int = runCatching {
            Files.getAttribute(File("/proc/self").toPath(), "unix:uid", LinkOption.NOFOLLOW_LINKS) as Int
        }.getOrDefault(-1)

        override fun statUid(pid: Int): Int? = runCatching {
            Files.getAttribute(File("/proc/$pid").toPath(), "unix:uid", LinkOption.NOFOLLOW_LINKS) as? Int
        }.getOrNull()

        override fun readlink(path: String): String? = runCatching {
            Files.readSymbolicLink(File(path).toPath()).toString()
        }.getOrNull()

        override fun kill(pid: Int, signal: Int) {
            runCatching {
                ProcessBuilder("kill", "-$signal", pid.toString()).start().waitFor(1, TimeUnit.SECONDS)
            }
        }
    }

    @Before
    fun setUp() {
        Assume.assumeTrue("/bin/sh is required for real child-process tests", File("/bin/sh").canExecute())
        tempDir = Files.createTempDirectory("feather-dsh-proc-test-").toFile()
        rootfs = File(tempDir, "rootfs").apply {
            mkdirs()
            File(this, "tmp").mkdirs()
        }
        prootTmp = File(tempDir, "proot-tmp").apply { mkdirs() }
    }

    @After
    fun tearDown() {
        FeatherRuntimeDownloader.deleteRecursivelySafely(tempDir)
    }

    private class RecordingListener : FeatherDshProcess.Listener {
        val logs = CopyOnWriteArrayList<String>()
        val readyLatch = CountDownLatch(1)
        val exitLatch = CountDownLatch(1)
        val readyUrl = AtomicReference<String?>(null)
        val readyToken = AtomicReference<String?>(null)
        val exitCode = AtomicReference<Int?>(null)
        val exitExpected = AtomicReference<Boolean?>(null)
        val exitReadySeen = AtomicReference<Boolean?>(null)

        override fun onLog(redactedLine: String) {
            logs += redactedLine
        }

        override fun onReady(source: FeatherDshProcess, baseUrl: String, token: String) {
            readyUrl.set(baseUrl)
            readyToken.set(token)
            readyLatch.countDown()
        }

        override fun onExit(source: FeatherDshProcess, exitCode: Int, expected: Boolean, readySeen: Boolean) {
            this.exitCode.set(exitCode)
            this.exitExpected.set(expected)
            this.exitReadySeen.set(readySeen)
            exitLatch.countDown()
        }
    }

    private fun createShellProcess(
        shellScript: String,
        listener: FeatherDshProcess.Listener,
        targetRootfs: File = rootfs,
        tokenTimeoutMs: Long = 10_000L,
        portReadyTimeoutMs: Long = 5_000L,
        gracefulStopTimeoutMs: Long = 1_500L,
        destroyRetryTimeoutMs: Long = 300L,
        reapTimeoutMs: Long = 500L,
    ): FeatherDshProcess = FeatherDshProcess(
        manifest = dummyManifest,
        rootfs = targetRootfs,
        totalMemoryBytes = 8L * PerformanceRules.GIB,
        lowRamDevice = false,
        listener = listener,
        prootTmpDirProvider = { prootTmp },
        launchPlanner = { _, chosenPort, _, _, _ ->
            FeatherLaunch.LaunchPlan(
                method = FeatherLaunch.LaunchMethod.DIRECT,
                argv = listOf("/bin/sh", "-c", shellScript),
                environment = mapOf(
                    "PATH" to (System.getenv("PATH") ?: "/usr/bin:/bin"),
                    "DSH_GO_RUNTIME_ROOT" to targetRootfs.canonicalPath,
                ),
                cwd = targetRootfs,
                port = chosenPort,
            )
        },
        procOps = linuxProcOps,
        tokenTimeoutMs = tokenTimeoutMs,
        portReadyTimeoutMs = portReadyTimeoutMs,
        gracefulStopTimeoutMs = gracefulStopTimeoutMs,
        prootQuitTimeoutMs = 300L,
        destroyRetryTimeoutMs = destroyRetryTimeoutMs,
        reapTimeoutMs = reapTimeoutMs,
    )

    @Test
    fun detectsAnsiWrappedReadyUrlWithRealLoopbackSocketAndRedactsLogs() {
        ServerSocket(0, 4, InetAddress.getByName("127.0.0.1")).use { server ->
            val port = server.localPort
            val launchTok = listOf("launch", "Tok", "Real", "98765").joinToString("_")
            val listener = RecordingListener()
            val script = """
                trap 'kill ${'$'}child 2>/dev/null; exit 0' TERM
                printf '\033[?25l\033[32mDSH ready:\033[0m http://127.0.0.1:$port/?token=$launchTok\n'
                sleep 30 &
                child=${'$'}!
                wait ${'$'}child
            """.trimIndent()

            val proc = createShellProcess(script, listener)
            try {
                proc.start()
                assertTrue("Timed out waiting for onReady", listener.readyLatch.await(5, TimeUnit.SECONDS))
                assertEquals("http://127.0.0.1:$port", listener.readyUrl.get())
                assertEquals(launchTok, listener.readyToken.get())
                assertEquals(port, proc.port)

                val logs = proc.recentLogs()
                assertTrue(logs.any { it.contains("DSH ready: http://127.0.0.1:$port/?token=•••") })
                assertTrue("Raw launch token must never appear in logs", logs.none { it.contains(launchTok) })
                assertTrue("CSI ?25l ANSI sequence must be stripped", logs.none { it.contains("\u001B") })
            } finally {
                proc.stop(expected = true)
                assertTrue(proc.awaitExit(5_000L))
            }
            assertTrue(listener.exitLatch.await(5, TimeUnit.SECONDS))
            assertEquals(true, listener.exitExpected.get())
            assertEquals(true, listener.exitReadySeen.get())
        }
    }

    @Test
    fun ignoresNonListeningDecoyUrlUntilRealLoopbackServerBinds() {
        // Reserve and close a decoy port so nothing is listening on it.
        val decoyPort = ServerSocket(0, 1, InetAddress.getByName("127.0.0.1")).use { it.localPort }
        ServerSocket(0, 4, InetAddress.getByName("127.0.0.1")).use { realServer ->
            val realPort = realServer.localPort
            val decoyTok = "decoy_unused_token"
            val realTok = "real_listening_token"
            val listener = RecordingListener()
            val script = """
                trap 'kill ${'$'}child 2>/dev/null; exit 0' TERM
                echo "noise http://127.0.0.1:$decoyPort/?token=$decoyTok"
                sleep 0.08
                echo "live http://127.0.0.1:$realPort/?token=$realTok"
                sleep 30 &
                child=${'$'}!
                wait ${'$'}child
            """.trimIndent()

            val proc = createShellProcess(script, listener, portReadyTimeoutMs = 3_000L)
            try {
                proc.start()
                assertTrue("Real listening URL must still trigger onReady after decoy", listener.readyLatch.await(5, TimeUnit.SECONDS))
                assertEquals("http://127.0.0.1:$realPort", listener.readyUrl.get())
                assertEquals(realTok, listener.readyToken.get())
                assertEquals(realPort, proc.port)
            } finally {
                proc.stop(expected = true)
                assertTrue(proc.awaitExit(5_000L))
            }
        }
    }

    @Test
    fun recentLogsEnforcesFiveHundredLineRingCap() {
        val listener = RecordingListener()
        val script = """
            i=0
            while [ ${'$'}i -lt 650 ]; do
              echo "log-line-${'$'}i"
              i=${'$'}((i + 1))
            done
        """.trimIndent()

        val proc = createShellProcess(script, listener)
        proc.start()
        assertTrue(proc.awaitExit(5_000L))
        assertTrue(listener.exitLatch.await(5, TimeUnit.SECONDS))

        val all = proc.recentLogs()
        assertEquals(FeatherDshProcess.MAX_LOG_LINES, all.size)
        assertEquals("log-line-150", all.first())
        assertEquals("log-line-649", all.last())

        val tail = proc.recentLogs(5)
        assertEquals(listOf("log-line-645", "log-line-646", "log-line-647", "log-line-648", "log-line-649"), tail)
        assertTrue(proc.recentLogs(0).isEmpty())
    }

    @Test
    fun redactsSecretsStraddlingTwoThousandCharTruncationBoundary() {
        val secretJsonTok = listOf("verySecret", "Boundary", "Token", "987654321").joinToString("")
        val dynamicApiKey = listOf("sk", "boundaryKey", "0123456789abcdef").joinToString("-")

        // 1. Direct FeatherLogRedactor verification on JSON token and provider key straddling char 2000.
        val paddingJson = "a".repeat(1984)
        val longJson = """{"pad":"$paddingJson","token":"$secretJsonTok","tail":"ok"}"""
        val redactedJson = FeatherLogRedactor.redactStateless(longJson)
        assertTrue("Redacted line must be capped at 2001 chars, got ${redactedJson.length}", redactedJson.length <= 2001)
        assertFalse("JSON token straddling char 2000 must not leak", redactedJson.contains("verySecret"))

        val paddingKey = "b".repeat(1992)
        val longKeyLine = "$paddingKey $dynamicApiKey trailing"
        val redactedKey = FeatherLogRedactor.redactStateless(longKeyLine)
        assertTrue(redactedKey.length <= 2001)
        assertFalse("Provider key straddling char 2000 must not leak", redactedKey.contains("boundaryKey"))

        // 2. Real child process stdout verification.
        val listener = RecordingListener()
        val script = """printf '%s\n' '$longJson'"""
        val proc = createShellProcess(script, listener)
        proc.start()
        assertTrue(proc.awaitExit(5_000L))
        val captured = proc.recentLogs()
        assertTrue(captured.any { it.contains(""""pad":"aaa""") })
        assertTrue(captured.none { it.contains("verySecret") })
    }

    @Test
    fun failsCleanlyOnStartupTokenTimeout() {
        val listener = RecordingListener()
        val script = """
            echo "booting without ready token"
            sleep 30
        """.trimIndent()

        val proc = createShellProcess(
            shellScript = script,
            listener = listener,
            tokenTimeoutMs = 300L,
            gracefulStopTimeoutMs = 200L,
            destroyRetryTimeoutMs = 150L,
        )
        proc.start()
        assertTrue("Expected startup timeout exit", listener.exitLatch.await(5, TimeUnit.SECONDS))
        assertTrue(proc.awaitExit(5_000L))
        assertEquals(false, listener.exitExpected.get())
        assertEquals(false, listener.exitReadySeen.get())
        assertNotNull(proc.startupError)
        assertTrue(proc.startupError.orEmpty().contains("Timed out"))
    }

    @Test
    fun supportsGracefulSigtermAndForcefulSigkillEscalation() {
        // 1. Graceful SIGTERM shutdown.
        val gracefulReady = CountDownLatch(1)
        val gracefulListener = object : FeatherDshProcess.Listener {
            val inner = RecordingListener()
            override fun onLog(redactedLine: String) {
                inner.onLog(redactedLine)
                if (redactedLine.contains("graceful-armed")) gracefulReady.countDown()
            }
            override fun onReady(source: FeatherDshProcess, baseUrl: String, token: String) =
                inner.onReady(source, baseUrl, token)
            override fun onExit(source: FeatherDshProcess, exitCode: Int, expected: Boolean, readySeen: Boolean) =
                inner.onExit(source, exitCode, expected, readySeen)
        }
        val gracefulScript = """
            trap 'echo caught-term; kill ${'$'}child 2>/dev/null; exit 0' TERM
            echo "graceful-armed"
            sleep 30 &
            child=${'$'}!
            wait ${'$'}child
        """.trimIndent()
        val gracefulProc = createShellProcess(gracefulScript, gracefulListener, gracefulStopTimeoutMs = 2_000L)
        gracefulProc.start()
        assertTrue(gracefulReady.await(5, TimeUnit.SECONDS))
        gracefulProc.stop(expected = true)
        assertTrue(gracefulProc.awaitExit(5_000L))
        assertTrue(gracefulListener.inner.exitLatch.await(5, TimeUnit.SECONDS))
        assertEquals(true, gracefulListener.inner.exitExpected.get())
        assertFalse(gracefulProc.isAlive)

        // 2. Stubborn process ignoring SIGTERM must escalate to forceful SIGKILL.
        val stubbornReady = CountDownLatch(1)
        val stubbornListener = object : FeatherDshProcess.Listener {
            val inner = RecordingListener()
            override fun onLog(redactedLine: String) {
                inner.onLog(redactedLine)
                if (redactedLine.contains("stubborn-armed")) stubbornReady.countDown()
            }
            override fun onReady(source: FeatherDshProcess, baseUrl: String, token: String) =
                inner.onReady(source, baseUrl, token)
            override fun onExit(source: FeatherDshProcess, exitCode: Int, expected: Boolean, readySeen: Boolean) =
                inner.onExit(source, exitCode, expected, readySeen)
        }
        val stubbornScript = """
            trap '' TERM
            echo "stubborn-armed"
            while true; do sleep 1; done
        """.trimIndent()
        val stubbornProc = createShellProcess(
            shellScript = stubbornScript,
            listener = stubbornListener,
            gracefulStopTimeoutMs = 200L,
            destroyRetryTimeoutMs = 150L,
            reapTimeoutMs = 300L,
        )
        stubbornProc.start()
        assertTrue(stubbornReady.await(5, TimeUnit.SECONDS))
        stubbornProc.stop(expected = true)
        assertTrue("Stubborn process must be killed via SIGKILL escalation", stubbornProc.awaitExit(5_000L))
        assertTrue(stubbornListener.inner.exitLatch.await(5, TimeUnit.SECONDS))
        assertFalse(stubbornProc.isAlive)
        assertEquals(true, stubbornListener.inner.exitExpected.get())
    }

    @Test
    fun stopStartRaceDoesNotKillNewlyRestartedProcessAndTightensProcMatching() {
        // 1. /proc cmdline & environ boundary matching must never confuse rootfs with rootfs.old.
        val root = "/data/user/0/app/files/runtime/rootfs"
        assertTrue(FeatherDshProcess.cmdlineMatchesRoot("--rootfs=$root\u0000--cwd=/root\u0000", root))
        assertTrue(FeatherDshProcess.cmdlineMatchesRoot("$root/opt/node/bin/node\u0000server.js\u0000", root))
        assertTrue(FeatherDshProcess.cmdlineMatchesRoot("-b\u0000$root:$root\u0000", root))
        assertFalse(FeatherDshProcess.cmdlineMatchesRoot("$root.old/opt/node/bin/node\u0000", root))
        assertFalse(FeatherDshProcess.cmdlineMatchesRoot("--rootfs=${root}2\u0000", root))

        assertTrue(FeatherDshProcess.environMatchesRoot("HOME=/root\u0000DSH_GO_RUNTIME_ROOT=$root\u0000", root))
        assertFalse(FeatherDshProcess.environMatchesRoot("DSH_GO_RUNTIME_ROOT=$root.old\u0000", root))

        // 2. Real stop() / start() overlap on the same rootfs: old stopper must NEVER kill proc2.
        ServerSocket(0, 4, InetAddress.getByName("127.0.0.1")).use { server ->
            val port = server.localPort
            val proc1Armed = CountDownLatch(1)
            val listener1 = object : FeatherDshProcess.Listener {
                override fun onLog(redactedLine: String) {
                    if (redactedLine.contains("proc1-armed")) proc1Armed.countDown()
                }
                override fun onReady(source: FeatherDshProcess, baseUrl: String, token: String) = Unit
                override fun onExit(source: FeatherDshProcess, exitCode: Int, expected: Boolean, readySeen: Boolean) = Unit
            }
            val proc1 = createShellProcess(
                shellScript = """
                    trap '' TERM
                    echo "proc1-armed"
                    while true; do sleep 1; done
                """.trimIndent(),
                listener = listener1,
                gracefulStopTimeoutMs = 700L,
                destroyRetryTimeoutMs = 200L,
                reapTimeoutMs = 400L,
            )

            val listener2 = RecordingListener()
            val proc2 = createShellProcess(
                shellScript = """
                    trap 'kill ${'$'}child 2>/dev/null; exit 0' TERM
                    echo "ready http://127.0.0.1:$port/?token=restarted_ok"
                    sleep 30 &
                    child=${'$'}!
                    wait ${'$'}child
                """.trimIndent(),
                listener = listener2,
                reapTimeoutMs = 150L,
            )

            try {
                proc1.start()
                assertTrue(proc1Armed.await(5, TimeUnit.SECONDS))

                // Trigger delayed stop on proc1 and immediately start proc2 on the SAME rootfs.
                proc1.stop(expected = true)
                proc2.start()

                assertTrue("proc2 must become ready", listener2.readyLatch.await(5, TimeUnit.SECONDS))
                // Wait for proc1's stopper + reapOwnedProcesses() to finish completely.
                assertTrue("proc1 teardown must finish", proc1.awaitExit(5_000L))
                Thread.sleep(150L)

                assertTrue("Delayed proc1 stopper must NEVER kill newly restarted proc2", proc2.isAlive)
                assertNull(listener2.exitCode.get())
            } finally {
                proc1.stop(expected = true)
                proc2.stop(expected = true)
                proc1.awaitExit(5_000L)
                proc2.awaitExit(5_000L)
            }
        }
    }
}
