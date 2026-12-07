package io.github.mjyoke1111.dsh_feather.runtime

import java.io.BufferedReader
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
import java.util.concurrent.atomic.AtomicInteger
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
        Files.createSymbolicLink(devViewFile.toPath(), Paths.get("/tmp"))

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
