package io.github.mjyoke1111.dsh_feather.runtime

import java.io.BufferedReader
import java.io.File
import java.io.IOException
import java.io.InputStreamReader
import java.io.OutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.nio.file.Files
import java.security.MessageDigest
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

class FeatherRuntimeDownloaderTest {

    private lateinit var tempDir: File
    private val downloader = FeatherRuntimeDownloader()

    @Before
    fun setUp() {
        tempDir = Files.createTempDirectory("feather-downloader-test-").toFile()
    }

    @After
    fun tearDown() {
        tempDir.deleteRecursively()
    }

    @Test
    fun freshDownloadVerifiesSha256AndRemovesPartFile() {
        val payload = samplePayload(128 * 1024 + 321)
        val expectedSha = sha256(payload)
        val target = File(tempDir, "rootfs.tar.xz")
        val part = File(tempDir, "${target.name}.part")
        val progressEvents = mutableListOf<Pair<Long, Long>>()

        withServer(
            configure = { server ->
                server.createContext("/rootfs.tar.xz") { exchange ->
                    serveRangePayload(exchange, payload)
                }
            },
        ) { baseUrl ->
            downloader.downloadFile(
                urlString = "$baseUrl/rootfs.tar.xz",
                targetFile = target,
                expectedSha256 = expectedSha,
                fallbackTotalBytes = payload.size.toLong(),
                onProgress = { done, total -> progressEvents += done to total },
                resumable = true,
            )
        }

        assertTrue(target.isFile)
        assertFalse(part.exists())
        assertArrayEquals(payload, target.readBytes())
        assertTrue(progressEvents.isNotEmpty())
        assertEquals(payload.size.toLong() to payload.size.toLong(), progressEvents.last())
    }

    @Test
    fun followsHttp302RedirectToFinalPayload() {
        val payload = samplePayload(64 * 1024 + 77)
        val expectedSha = sha256(payload)
        val target = File(tempDir, "manifest.json")
        val part = File(tempDir, "${target.name}.part")
        val redirectHits = AtomicInteger(0)

        withServer(
            configure = { server ->
                server.createContext("/release/manifest.json") { exchange ->
                    redirectHits.incrementAndGet()
                    exchange.responseHeaders.set("Location", "/cdn/manifest.json")
                    exchange.sendResponseHeaders(302, -1L)
                    exchange.close()
                }
                server.createContext("/cdn/manifest.json") { exchange ->
                    serveRangePayload(exchange, payload)
                }
            },
        ) { baseUrl ->
            downloader.downloadFile(
                urlString = "$baseUrl/release/manifest.json",
                targetFile = target,
                expectedSha256 = expectedSha,
                fallbackTotalBytes = 0L,
                onProgress = { _, _ -> },
                resumable = false,
            )
        }

        assertEquals(1, redirectHits.get())
        assertTrue(target.isFile)
        assertFalse(part.exists())
        assertArrayEquals(payload, target.readBytes())
    }

    @Test
    fun resumesPartialDownloadViaHttp206PartialContent() {
        val payload = samplePayload(100 * 1024 + 555)
        val expectedSha = sha256(payload)
        val offset = (payload.size * 40) / 100
        val target = File(tempDir, "rootfs.tar.xz")
        val part = File(tempDir, "${target.name}.part")
        part.writeBytes(payload.copyOfRange(0, offset))

        val receivedRanges = CopyOnWriteArrayList<String?>()
        val progressEvents = mutableListOf<Pair<Long, Long>>()

        withServer(
            configure = { server ->
                server.createContext("/rootfs.tar.xz") { exchange ->
                    receivedRanges += exchange.requestHeaders.getFirst("Range")
                    serveRangePayload(exchange, payload)
                }
            },
        ) { baseUrl ->
            downloader.downloadFile(
                urlString = "$baseUrl/rootfs.tar.xz",
                targetFile = target,
                expectedSha256 = expectedSha,
                fallbackTotalBytes = payload.size.toLong(),
                onProgress = { done, total -> progressEvents += done to total },
                resumable = true,
            )
        }

        assertEquals(listOf("bytes=$offset-"), receivedRanges.toList())
        assertTrue(target.isFile)
        assertFalse(part.exists())
        assertArrayEquals(payload, target.readBytes())
        assertTrue(progressEvents.isNotEmpty())
        assertEquals(offset.toLong() to payload.size.toLong(), progressEvents.first())
        assertEquals(payload.size.toLong() to payload.size.toLong(), progressEvents.last())
    }

    @Test
    fun forwardsRangeHeaderAcrossHttp302Redirect() {
        val payload = samplePayload(80 * 1024 + 19)
        val expectedSha = sha256(payload)
        val offset = (payload.size * 40) / 100
        val target = File(tempDir, "rootfs.tar.xz")
        val part = File(tempDir, "${target.name}.part")
        part.writeBytes(payload.copyOfRange(0, offset))

        val redirectHopRanges = CopyOnWriteArrayList<String?>()
        val finalHopRanges = CopyOnWriteArrayList<String?>()

        withServer(
            configure = { server ->
                server.createContext("/release/rootfs.tar.xz") { exchange ->
                    redirectHopRanges += exchange.requestHeaders.getFirst("Range")
                    exchange.responseHeaders.set("Location", "/cdn/rootfs.tar.xz")
                    exchange.sendResponseHeaders(302, -1L)
                    exchange.close()
                }
                server.createContext("/cdn/rootfs.tar.xz") { exchange ->
                    finalHopRanges += exchange.requestHeaders.getFirst("Range")
                    serveRangePayload(exchange, payload)
                }
            },
        ) { baseUrl ->
            downloader.downloadFile(
                urlString = "$baseUrl/release/rootfs.tar.xz",
                targetFile = target,
                expectedSha256 = expectedSha,
                fallbackTotalBytes = payload.size.toLong(),
                onProgress = { _, _ -> },
                resumable = true,
            )
        }

        assertEquals(listOf("bytes=$offset-"), redirectHopRanges.toList())
        assertEquals(listOf("bytes=$offset-"), finalHopRanges.toList())
        assertTrue(target.isFile)
        assertFalse(part.exists())
        assertArrayEquals(payload, target.readBytes())
    }

    @Test
    fun fallsBackCleanlyWhenServerIgnoresRangeAndReturns200() {
        val payload = samplePayload(96 * 1024 + 13)
        val expectedSha = sha256(payload)
        val offset = (payload.size * 40) / 100
        val target = File(tempDir, "rootfs.tar.xz")
        val part = File(tempDir, "${target.name}.part")
        part.writeBytes(payload.copyOfRange(0, offset))

        val receivedRanges = CopyOnWriteArrayList<String?>()

        withServer(
            configure = { server ->
                server.createContext("/rootfs.tar.xz") { exchange ->
                    receivedRanges += exchange.requestHeaders.getFirst("Range")
                    exchange.sendResponseHeaders(200, payload.size.toLong())
                    exchange.responseBody.use { out -> out.write(payload) }
                }
            },
        ) { baseUrl ->
            downloader.downloadFile(
                urlString = "$baseUrl/rootfs.tar.xz",
                targetFile = target,
                expectedSha256 = expectedSha,
                fallbackTotalBytes = payload.size.toLong(),
                onProgress = { _, _ -> },
                resumable = true,
            )
        }

        assertEquals(listOf("bytes=$offset-"), receivedRanges.toList())
        assertTrue(target.isFile)
        assertFalse(part.exists())
        assertArrayEquals(payload, target.readBytes())
    }

    @Test
    fun handlesHttp416WhenPartFileIsAlreadyCompleteAndValid() {
        val payload = samplePayload(48 * 1024 + 9)
        val expectedSha = sha256(payload)
        val target = File(tempDir, "rootfs.tar.xz")
        val part = File(tempDir, "${target.name}.part")
        part.writeBytes(payload)

        val requestCount = AtomicInteger(0)

        withServer(
            configure = { server ->
                server.createContext("/rootfs.tar.xz") { exchange ->
                    requestCount.incrementAndGet()
                    serveRangePayload(exchange, payload)
                }
            },
        ) { baseUrl ->
            downloader.downloadFile(
                urlString = "$baseUrl/rootfs.tar.xz",
                targetFile = target,
                expectedSha256 = expectedSha,
                fallbackTotalBytes = payload.size.toLong(),
                onProgress = { _, _ -> },
                resumable = true,
            )
        }

        assertEquals(1, requestCount.get())
        assertTrue(target.isFile)
        assertFalse(part.exists())
        assertArrayEquals(payload, target.readBytes())
    }

    @Test
    fun handlesHttp416WhenPartFileIsOversizedOrCorruptByRetryingFromZero() {
        val payload = samplePayload(48 * 1024 + 9)
        val expectedSha = sha256(payload)
        val target = File(tempDir, "rootfs.tar.xz")
        val part = File(tempDir, "${target.name}.part")
        part.writeBytes(payload + byteArrayOf(1, 2, 3, 4))

        val receivedRanges = CopyOnWriteArrayList<String?>()

        withServer(
            configure = { server ->
                server.createContext("/rootfs.tar.xz") { exchange ->
                    receivedRanges += exchange.requestHeaders.getFirst("Range")
                    serveRangePayload(exchange, payload)
                }
            },
        ) { baseUrl ->
            downloader.downloadFile(
                urlString = "$baseUrl/rootfs.tar.xz",
                targetFile = target,
                expectedSha256 = expectedSha,
                fallbackTotalBytes = payload.size.toLong(),
                onProgress = { _, _ -> },
                resumable = true,
            )
        }

        assertEquals(listOf("bytes=${payload.size + 4}-", null), receivedRanges.toList())
        assertTrue(target.isFile)
        assertFalse(part.exists())
        assertArrayEquals(payload, target.readBytes())
    }

    @Test
    fun deletesPartFileAndThrowsOnCorruptChecksumMismatch() {
        val payload = samplePayload(64 * 1024)
        val wrongSha = "0".repeat(64)
        val target = File(tempDir, "rootfs.tar.xz")
        val part = File(tempDir, "${target.name}.part")

        withServer(
            configure = { server ->
                server.createContext("/rootfs.tar.xz") { exchange ->
                    serveRangePayload(exchange, payload)
                }
            },
        ) { baseUrl ->
            val err = assertThrows(IOException::class.java) {
                downloader.downloadFile(
                    urlString = "$baseUrl/rootfs.tar.xz",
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
    }

    @Test
    fun deletesCorruptResumedPartFileAndThrowsChecksumMismatch() {
        val payload = samplePayload(80 * 1024 + 33)
        val expectedSha = sha256(payload)
        val offset = (payload.size * 40) / 100
        val target = File(tempDir, "rootfs.tar.xz")
        val part = File(tempDir, "${target.name}.part")
        val corruptedPrefix = payload.copyOfRange(0, offset).also { it[0] = (it[0].toInt() xor 0xFF).toByte() }
        part.writeBytes(corruptedPrefix)

        withServer(
            configure = { server ->
                server.createContext("/rootfs.tar.xz") { exchange ->
                    serveRangePayload(exchange, payload)
                }
            },
        ) { baseUrl ->
            val err = assertThrows(IOException::class.java) {
                downloader.downloadFile(
                    urlString = "$baseUrl/rootfs.tar.xz",
                    targetFile = target,
                    expectedSha256 = expectedSha,
                    fallbackTotalBytes = payload.size.toLong(),
                    onProgress = { _, _ -> },
                    resumable = true,
                )
            }
            assertTrue(err.message.orEmpty().contains("Checksum mismatch"))
        }

        assertFalse(target.exists())
        assertFalse(part.exists())
    }

    @Test
    fun preservesPartFileOnCancellationMidDownloadAndResumesOnRetry() {
        val payload = samplePayload(640 * 1024)
        val expectedSha = sha256(payload)
        val target = File(tempDir, "rootfs.tar.xz")
        val part = File(tempDir, "${target.name}.part")
        val cancelled = AtomicBoolean(false)
        val receivedRanges = CopyOnWriteArrayList<String?>()

        withServer(
            configure = { server ->
                server.createContext("/rootfs.tar.xz") { exchange ->
                    receivedRanges += exchange.requestHeaders.getFirst("Range")
                    runCatching {
                        val rangeHeader = exchange.requestHeaders.getFirst("Range")
                        if (rangeHeader != null) {
                            serveRangePayload(exchange, payload)
                        } else {
                            exchange.sendResponseHeaders(200, payload.size.toLong())
                            exchange.responseBody.use { out ->
                                var pos = 0
                                while (pos < payload.size) {
                                    val chunk = minOf(16 * 1024, payload.size - pos)
                                    out.write(payload, pos, chunk)
                                    out.flush()
                                    pos += chunk
                                }
                            }
                        }
                    }
                }
            },
        ) { baseUrl ->
            assertThrows(IOException::class.java) {
                downloader.downloadFile(
                    urlString = "$baseUrl/rootfs.tar.xz",
                    targetFile = target,
                    expectedSha256 = expectedSha,
                    fallbackTotalBytes = payload.size.toLong(),
                    onProgress = { done, _ ->
                        if (done > 0L && done < payload.size.toLong()) {
                            cancelled.set(true)
                        }
                    },
                    isCancelled = { cancelled.get() },
                    resumable = true,
                )
            }

            assertFalse(target.exists())
            assertTrue(part.isFile)
            val savedBytes = part.length()
            assertTrue("Expected partial file > 0 bytes, got $savedBytes", savedBytes > 0L)
            assertTrue("Expected partial file < full payload, got $savedBytes", savedBytes < payload.size.toLong())

            cancelled.set(false)
            downloader.downloadFile(
                urlString = "$baseUrl/rootfs.tar.xz",
                targetFile = target,
                expectedSha256 = expectedSha,
                fallbackTotalBytes = payload.size.toLong(),
                onProgress = { _, _ -> },
                isCancelled = { false },
                resumable = true,
            )

            assertEquals(listOf(null, "bytes=$savedBytes-"), receivedRanges.toList())
        }

        assertTrue(target.isFile)
        assertFalse(part.exists())
        assertArrayEquals(payload, target.readBytes())
    }

    @Test
    fun preservesPartFileOnNetworkDropMidDownloadAndResumesOnRetry() {
        val payload = samplePayload(512 * 1024)
        val expectedSha = sha256(payload)
        val cutBytes = 300 * 1024
        val target = File(tempDir, "rootfs.tar.xz")
        val part = File(tempDir, "${target.name}.part")
        val attempt = AtomicInteger(0)
        val progressSeen = CountDownLatch(1)
        val receivedRanges = CopyOnWriteArrayList<String?>()

        withServer(
            configure = { server ->
                server.createContext("/rootfs.tar.xz") { exchange ->
                    receivedRanges += exchange.requestHeaders.getFirst("Range")
                    if (attempt.incrementAndGet() == 1) {
                        runCatching {
                            exchange.sendResponseHeaders(200, payload.size.toLong())
                            val out = exchange.responseBody
                            var pos = 0
                            while (pos < cutBytes) {
                                val chunk = minOf(16 * 1024, cutBytes - pos)
                                out.write(payload, pos, chunk)
                                out.flush()
                                pos += chunk
                            }
                            progressSeen.await(5, TimeUnit.SECONDS)
                            exchange.close()
                        }
                    } else {
                        serveRangePayload(exchange, payload)
                    }
                }
            },
        ) { baseUrl ->
            assertThrows(IOException::class.java) {
                downloader.downloadFile(
                    urlString = "$baseUrl/rootfs.tar.xz",
                    targetFile = target,
                    expectedSha256 = expectedSha,
                    fallbackTotalBytes = payload.size.toLong(),
                    onProgress = { done, _ ->
                        if (done > 0L) progressSeen.countDown()
                    },
                    resumable = true,
                )
            }

            assertFalse(target.exists())
            assertTrue(part.isFile)
            val savedBytes = part.length()
            assertTrue("Expected partial file > 0 bytes after drop, got $savedBytes", savedBytes > 0L)
            assertTrue("Expected partial file < payload size, got $savedBytes", savedBytes < payload.size.toLong())

            downloader.downloadFile(
                urlString = "$baseUrl/rootfs.tar.xz",
                targetFile = target,
                expectedSha256 = expectedSha,
                fallbackTotalBytes = payload.size.toLong(),
                onProgress = { _, _ -> },
                resumable = true,
            )

            assertEquals(listOf(null, "bytes=$savedBytes-"), receivedRanges.toList())
        }

        assertTrue(target.isFile)
        assertFalse(part.exists())
        assertArrayEquals(payload, target.readBytes())
    }

    @Test
    fun deletesPartFileOnFailureWhenNotResumable() {
        val payload = samplePayload(640 * 1024)
        val expectedSha = sha256(payload)
        val target = File(tempDir, "manifest.json")
        val part = File(tempDir, "${target.name}.part")
        val cancelled = AtomicBoolean(false)

        withServer(
            configure = { server ->
                server.createContext("/manifest.json") { exchange ->
                    runCatching {
                        exchange.sendResponseHeaders(200, payload.size.toLong())
                        exchange.responseBody.use { out ->
                            var pos = 0
                            while (pos < payload.size) {
                                val chunk = minOf(16 * 1024, payload.size - pos)
                                out.write(payload, pos, chunk)
                                out.flush()
                                pos += chunk
                            }
                        }
                    }
                }
            },
        ) { baseUrl ->
            assertThrows(IOException::class.java) {
                downloader.downloadFile(
                    urlString = "$baseUrl/manifest.json",
                    targetFile = target,
                    expectedSha256 = expectedSha,
                    fallbackTotalBytes = payload.size.toLong(),
                    onProgress = { done, _ -> if (done > 0L) cancelled.set(true) },
                    isCancelled = { cancelled.get() },
                    resumable = false,
                )
            }
        }

        assertFalse(target.exists())
        assertFalse(part.exists())
    }

    @Test
    fun parsesContentRangeHeadersCorrectly() {
        val standard = FeatherRuntimeDownloader.parseContentRange("bytes 1000-1999/2000")
        assertNotNull(standard)
        assertEquals(1000L, standard!!.start)
        assertEquals(1999L, standard.end)
        assertEquals(2000L, standard.totalLength)

        val unknownTotal = FeatherRuntimeDownloader.parseContentRange("BYTES 512-1023/*")
        assertNotNull(unknownTotal)
        assertEquals(512L, unknownTotal!!.start)
        assertEquals(1023L, unknownTotal.end)
        assertNull(unknownTotal.totalLength)

        assertNull(FeatherRuntimeDownloader.parseContentRange(null))
        assertNull(FeatherRuntimeDownloader.parseContentRange(""))
        assertNull(FeatherRuntimeDownloader.parseContentRange("bytes */2000"))
        assertNull(FeatherRuntimeDownloader.parseContentRange("bytes 200-100/2000"))
        assertNull(FeatherRuntimeDownloader.parseContentRange("bytes 0-2000/2000"))
    }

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

    private fun serveRangePayload(exchange: MiniHttpExchange, payload: ByteArray) {
        val rangeHeader = exchange.requestHeaders.getFirst("Range")
        if (rangeHeader != null && rangeHeader.startsWith("bytes=")) {
            val start = rangeHeader.removePrefix("bytes=").substringBefore('-').toLongOrNull() ?: -1L
            if (start < 0L || start >= payload.size.toLong()) {
                exchange.responseHeaders.set("Content-Range", "bytes */${payload.size}")
                exchange.sendResponseHeaders(416, -1L)
                exchange.close()
                return
            }
            val startInt = start.toInt()
            val remaining = payload.size - startInt
            exchange.responseHeaders.set(
                "Content-Range",
                "bytes $startInt-${payload.size - 1}/${payload.size}",
            )
            exchange.sendResponseHeaders(206, remaining.toLong())
            exchange.responseBody.use { out ->
                out.write(payload, startInt, remaining)
            }
            return
        }
        exchange.sendResponseHeaders(200, payload.size.toLong())
        exchange.responseBody.use { out ->
            out.write(payload)
        }
    }

    private fun samplePayload(size: Int): ByteArray = ByteArray(size) { i ->
        ((i * 31 + 17) xor (i ushr 7)).toByte()
    }

    private fun sha256(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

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
                302 -> "Found"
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
                    val socket = try {
                        serverSocket.accept()
                    } catch (_: IOException) {
                        break
                    }
                    pool.execute { handle(socket) }
                }
            }, "mini-http-accept").apply {
                isDaemon = true
                start()
            }
        }

        fun stop() {
            running = false
            runCatching { serverSocket.close() }
            acceptThread?.interrupt()
        }

        private fun handle(socket: Socket) {
            try {
                socket.soTimeout = 10_000
                val reader = BufferedReader(InputStreamReader(socket.getInputStream(), Charsets.US_ASCII))
                val requestLine = reader.readLine() ?: return
                val path = requestLine.split(' ').getOrNull(1)?.substringBefore('?') ?: "/"
                val reqHeaders = MiniHeaders()
                while (true) {
                    val line = reader.readLine() ?: break
                    if (line.isEmpty()) break
                    val colon = line.indexOf(':')
                    if (colon > 0) {
                        reqHeaders.set(line.substring(0, colon).trim(), line.substring(colon + 1).trim())
                    }
                }
                val exchange = MiniHttpExchange(socket, reqHeaders)
                val handler = handlers[path]
                if (handler != null) {
                    handler(exchange)
                } else {
                    exchange.sendResponseHeaders(404, 0L)
                    exchange.close()
                }
            } catch (_: Exception) {
            } finally {
                runCatching { socket.close() }
            }
        }
    }
}
