package io.github.mjyoke1111.dsh_feather.runtime

import java.io.BufferedReader
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStreamReader
import java.io.OutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.URL
import java.nio.file.Files
import java.nio.file.Paths
import java.security.MessageDigest
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import java.util.zip.GZIPOutputStream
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
import org.tukaani.xz.LZMA2Options
import org.tukaani.xz.XZOutputStream

class FeatherRuntimeDownloaderTest {

    private lateinit var tempDir: File
    private val downloader = FeatherRuntimeDownloader()

    @Before
    fun setUp() {
        tempDir = Files.createTempDirectory("feather-downloader-test-").toFile()
    }

    @After
    fun tearDown() {
        FeatherRuntimeDownloader.deleteRecursivelySafely(tempDir)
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

        val singleAttemptDownloader = FeatherRuntimeDownloader(
            maxRetries = 1,
            retryBaseDelayMs = 1L,
        )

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
                singleAttemptDownloader.downloadFile(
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

            singleAttemptDownloader.downloadFile(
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

    @Test
    fun segmentedParallelDownloadVerifiesPipelinedSha256AndRemovesState() {
        val payload = samplePayload(160 * 1024 + 777)
        val expectedSha = sha256(payload)
        val segDownloader = FeatherRuntimeDownloader(
            segmentedThresholdBytes = 64 * 1024L,
            segmentSizeBytes = 16 * 1024L,
            maxSegmentWorkers = 4,
        )
        val target = File(tempDir, "rootfs-seg.tar.xz")
        val part = File(tempDir, "${target.name}.part")
        val state = FeatherRuntimeDownloader.segmentStateFile(part)
        val headCount = AtomicInteger(0)
        val rangeRequests = CopyOnWriteArrayList<String>()
        val progressEvents = CopyOnWriteArrayList<Pair<Long, Long>>()

        withServer(
            configure = { server ->
                server.createContext("/rootfs-seg.tar.xz") { exchange ->
                    if (exchange.method == "HEAD") {
                        headCount.incrementAndGet()
                    } else {
                        exchange.requestHeaders.getFirst("Range")?.let { rangeRequests += it }
                    }
                    serveRangePayload(exchange, payload, advertiseRanges = true, etag = "\"seg-v1\"")
                }
            },
        ) { baseUrl ->
            segDownloader.downloadFile(
                urlString = "$baseUrl/rootfs-seg.tar.xz",
                targetFile = target,
                expectedSha256 = expectedSha,
                fallbackTotalBytes = payload.size.toLong(),
                onProgress = { done, total -> progressEvents += done to total },
                resumable = true,
            )
        }

        assertTrue("Expected HEAD probe", headCount.get() >= 1)
        assertEquals(11, rangeRequests.size)
        assertTrue(target.isFile)
        assertFalse(part.exists())
        assertFalse(state.exists())
        assertArrayEquals(payload, target.readBytes())
        assertTrue(progressEvents.isNotEmpty())
        assertEquals(payload.size.toLong() to payload.size.toLong(), progressEvents.last())
    }

    @Test
    fun segmentedDownloadResumesOnlyIncompleteChunksFromStateFile() {
        val chunkSize = 16 * 1024
        val payload = samplePayload(chunkSize * 8 + 123) // 9 chunks (0..8)
        val expectedSha = sha256(payload)
        val segDownloader = FeatherRuntimeDownloader(
            segmentedThresholdBytes = 64 * 1024L,
            segmentSizeBytes = chunkSize.toLong(),
            maxSegmentWorkers = 4,
        )
        val target = File(tempDir, "rootfs-resume.tar.xz")
        val part = File(tempDir, "${target.name}.part")
        val state = FeatherRuntimeDownloader.segmentStateFile(part)

        // Pre-populate chunks 0, 2, 4 in the part file and persist matching .state bitset.
        val partialBytes = ByteArray(payload.size)
        val preCompleted = booleanArrayOf(true, false, true, false, true, false, false, false, false)
        for (idx in preCompleted.indices) {
            if (preCompleted[idx]) {
                val start = idx * chunkSize
                val end = minOf(start + chunkSize, payload.size)
                System.arraycopy(payload, start, partialBytes, start, end - start)
            }
        }
        part.writeBytes(partialBytes)
        FeatherRuntimeDownloader.persistSegmentState(
            stateFile = state,
            totalBytes = payload.size.toLong(),
            segmentSize = chunkSize.toLong(),
            etag = "\"resume-etag\"",
            expectedSha256 = expectedSha,
            completed = preCompleted,
        )

        val fetchedRanges = CopyOnWriteArrayList<String>()
        withServer(
            configure = { server ->
                server.createContext("/rootfs-resume.tar.xz") { exchange ->
                    if (exchange.method == "GET") {
                        exchange.requestHeaders.getFirst("Range")?.let { fetchedRanges += it }
                    }
                    serveRangePayload(exchange, payload, advertiseRanges = true, etag = "\"resume-etag\"")
                }
            },
        ) { baseUrl ->
            segDownloader.downloadFile(
                urlString = "$baseUrl/rootfs-resume.tar.xz",
                targetFile = target,
                expectedSha256 = expectedSha,
                fallbackTotalBytes = payload.size.toLong(),
                onProgress = { _, _ -> },
                resumable = true,
            )
        }

        // Only the 6 incomplete chunks (1, 3, 5, 6, 7, 8) should have been fetched.
        assertEquals(6, fetchedRanges.size)
        assertFalse(fetchedRanges.contains("bytes=0-${chunkSize - 1}"))
        assertTrue(target.isFile)
        assertFalse(part.exists())
        assertFalse(state.exists())
        assertArrayEquals(payload, target.readBytes())
    }

    @Test
    fun segmentedDownloadReResolvesUrlOnHttp403SasExpiry() {
        val payload = samplePayload(80 * 1024 + 51)
        val expectedSha = sha256(payload)
        val segDownloader = FeatherRuntimeDownloader(
            segmentedThresholdBytes = 32 * 1024L,
            segmentSizeBytes = 16 * 1024L,
            maxSegmentWorkers = 3,
        )
        val target = File(tempDir, "rootfs-sas.tar.xz")
        val redirectCount = AtomicInteger(0)
        val expiredHits = AtomicInteger(0)
        val freshHits = AtomicInteger(0)

        withServer(
            configure = { server ->
                server.createContext("/release/rootfs.tar.xz") { exchange ->
                    val hop = redirectCount.incrementAndGet()
                    val dest = if (hop == 1) "/sas-expired" else "/sas-fresh"
                    exchange.responseHeaders.set("Location", dest)
                    exchange.sendResponseHeaders(302, -1L)
                    exchange.close()
                }
                server.createContext("/sas-expired") { exchange ->
                    if (exchange.method == "HEAD") {
                        serveRangePayload(exchange, payload, advertiseRanges = true)
                    } else {
                        expiredHits.incrementAndGet()
                        exchange.sendResponseHeaders(403, 0L)
                        exchange.close()
                    }
                }
                server.createContext("/sas-fresh") { exchange ->
                    if (exchange.method == "GET") freshHits.incrementAndGet()
                    serveRangePayload(exchange, payload, advertiseRanges = true)
                }
            },
        ) { baseUrl ->
            segDownloader.downloadFile(
                urlString = "$baseUrl/release/rootfs.tar.xz",
                targetFile = target,
                expectedSha256 = expectedSha,
                fallbackTotalBytes = payload.size.toLong(),
                onProgress = { _, _ -> },
                resumable = true,
            )
        }

        assertTrue("Expected initial SAS URL to fail with 403", expiredHits.get() >= 1)
        assertTrue("Expected redirect re-resolution", redirectCount.get() >= 2)
        assertTrue("Expected fresh SAS URL to serve chunks", freshHits.get() >= 5)
        assertArrayEquals(payload, target.readBytes())
    }

    @Test
    fun rejectsHttpsToHttpDowngradeAndNonHttpRedirects() {
        val err = assertThrows(IOException::class.java) {
            FeatherRuntimeDownloader.validateRedirectUrl(
                URL("https://github.com/mjyoke1111/dsh-Go/releases/download/r15/rootfs.tar.xz"),
                URL("http://insecure.cdn.example.com/rootfs.tar.xz"),
            )
        }
        assertTrue(err.message.orEmpty().contains("HTTPS to HTTP"))

        assertThrows(IOException::class.java) {
            FeatherRuntimeDownloader.validateRedirectUrl(
                URL("https://github.com/file"),
                URL("file:///etc/passwd"),
            )
        }

        // Same-scheme HTTPS and HTTP -> HTTPS upgrade are permitted.
        FeatherRuntimeDownloader.validateRedirectUrl(
            URL("https://github.com/file"),
            URL("https://objects.githubusercontent.com/file"),
        )
        FeatherRuntimeDownloader.validateRedirectUrl(
            URL("http://127.0.0.1:8080/a"),
            URL("https://example.com/a"),
        )
    }

    @Test
    fun rejectsMissingOrMismatchedContentRangeOnHttp206() {
        val payload = samplePayload(64 * 1024)
        val offset = 16 * 1024
        val target = File(tempDir, "rootfs-206.tar.xz")
        val part = File(tempDir, "${target.name}.part")
        part.writeBytes(payload.copyOfRange(0, offset))

        withServer(
            configure = { server ->
                server.createContext("/missing-cr") { exchange ->
                    exchange.sendResponseHeaders(206, (payload.size - offset).toLong())
                    exchange.responseBody.use { out -> out.write(payload, offset, payload.size - offset) }
                }
                server.createContext("/wrong-cr") { exchange ->
                    exchange.responseHeaders.set("Content-Range", "bytes 0-${payload.size - 1}/${payload.size}")
                    exchange.sendResponseHeaders(206, payload.size.toLong())
                    exchange.responseBody.use { out -> out.write(payload) }
                }
            },
        ) { baseUrl ->
            val errMissing = assertThrows(IOException::class.java) {
                downloader.downloadFile(
                    urlString = "$baseUrl/missing-cr",
                    targetFile = target,
                    expectedSha256 = sha256(payload),
                    fallbackTotalBytes = payload.size.toLong(),
                    onProgress = { _, _ -> },
                    resumable = true,
                )
            }
            assertTrue(errMissing.message.orEmpty().contains("Content-Range"))
            assertEquals(offset.toLong(), part.length())

            val errWrong = assertThrows(IOException::class.java) {
                downloader.downloadFile(
                    urlString = "$baseUrl/wrong-cr",
                    targetFile = target,
                    expectedSha256 = sha256(payload),
                    fallbackTotalBytes = payload.size.toLong(),
                    onProgress = { _, _ -> },
                    resumable = true,
                )
            }
            assertTrue(errWrong.message.orEmpty().contains("Content-Range"))
            assertEquals(offset.toLong(), part.length())
        }
        assertFalse(target.exists())
    }

    @Test
    fun activateRootfsRollsBackCleanlyAndKeysPartFileByShaPrefix() {
        val baseDir = File(tempDir, "runtime").apply { mkdirs() }
        val rootfs = File(baseDir, "rootfs").apply { mkdirs() }
        val userHome = File(rootfs, "root").apply { mkdirs() }
        val userWs = File(rootfs, "data/ws").apply { mkdirs() }
        File(userHome, "profile.txt").writeText("keep-home")
        File(userWs, "project.txt").writeText("keep-workspace")
        val versionFile = File(baseDir, "rootfs.version").apply { writeText("r14-prev\n") }

        val staging = File(baseDir, "staging").apply { mkdirs() }
        File(staging, "root").mkdirs()
        File(staging, "data/ws").mkdirs()
        val missingManifestTemp = File(baseDir, "manifest.json.missing")

        // Activation fails at manifest commit after retiring old rootfs & restoring carries -> must roll back!
        assertThrows(IOException::class.java) {
            downloader.activateRootfs(baseDir, staging, missingManifestTemp, "r15-new")
        }

        assertTrue(rootfs.isDirectory)
        assertEquals("keep-home", File(rootfs, "root/profile.txt").readText())
        assertEquals("keep-workspace", File(rootfs, "data/ws/project.txt").readText())
        assertEquals("r14-prev\n", versionFile.readText())

        // Symlinked root/home inside existing rootfs must not be moved as real directory.
        val outside = File(tempDir, "outside-home").apply { mkdirs() }
        File(outside, "secret.txt").writeText("outside")
        FeatherRuntimeDownloader.deleteRecursivelySafely(File(rootfs, "root"))
        Files.createSymbolicLink(File(rootfs, "root").toPath(), Paths.get(outside.absolutePath))
        val goodManifestTemp = File(baseDir, "manifest.json.download").apply { writeText("{\"schema\":1}") }
        downloader.activateRootfs(baseDir, staging, goodManifestTemp, "r15-new")
        assertTrue(outside.isDirectory)
        assertEquals("outside", File(outside, "secret.txt").readText())
        assertEquals("keep-workspace", File(rootfs, "data/ws/project.txt").readText())
        assertEquals("r15-new\n", versionFile.readText())

        // Rootfs .part file is keyed by first 12 hex chars of rootfs SHA-256.
        val partA = FeatherRuntimeDownloader.rootfsPartFile(baseDir, "rootfs-arm64-v8a.tar.xz", "abcdef0123456789".repeat(4))
        val partB = FeatherRuntimeDownloader.rootfsPartFile(baseDir, "rootfs-arm64-v8a.tar.xz", "9999998888887777".repeat(4))
        assertEquals("rootfs-arm64-v8a.tar.xz.abcdef012345.part", partA.name)
        assertEquals("rootfs-arm64-v8a.tar.xz.999999888888.part", partB.name)
    }

    @Test
    fun extractArchiveDispatchesTarZstToNativeExtractorWithProgress() {
        val zstFile = File(tempDir, "rootfs-arm64-v8a.tar.zst").apply {
            writeBytes(ByteArray(2 * 1024 * 1024) { (it and 0xFF).toByte() })
        }
        val staging = File(tempDir, "staging-zst")
        val progress = mutableListOf<Pair<Long, Long>>()
        val logs = mutableListOf<String>()
        var capturedWorkers = -1
        var capturedFile: File? = null
        var capturedDest: File? = null

        downloader.extractArchive(
            archiveFile = zstFile,
            staging = staging,
            onExtractProgress = { done, total -> progress += done to total },
            onLog = { logs += it },
            nativeAvailable = { true },
            nativeWorkers = { 4 },
            nativeExtract = { file, dest, workers, _, onProgress ->
                capturedFile = file
                capturedDest = dest
                capturedWorkers = workers
                val total = file.length()
                onProgress(512L * 1024L, total, 120)
                onProgress(1024L * 1024L, total, 260)
                onProgress(total, total, 512)
                File(dest, "extracted.ok").writeText("native-zstd")
            },
        )

        assertEquals(zstFile, capturedFile)
        assertEquals(staging, capturedDest)
        assertEquals(4, capturedWorkers)
        assertEquals("native-zstd", File(staging, "extracted.ok").readText())
        assertTrue(logs.any { it.contains("native Zstd extractor") })
        assertTrue(progress.size >= 3)
        assertEquals(zstFile.length() to zstFile.length(), progress.last())
        for (i in 1 until progress.size) {
            assertTrue(progress[i].first >= progress[i - 1].first)
        }
    }

    @Test
    fun extractArchiveFailsClearlyWhenNativeExtractorUnavailableForTarZst() {
        val zstFile = File(tempDir, "rootfs-arm64-v8a.tar.zst").apply {
            writeBytes(byteArrayOf(0x28, 0xB5.toByte(), 0x2F, 0xFD.toByte()))
        }
        val staging = File(tempDir, "staging-missing-native")
        val invoked = AtomicBoolean(false)

        // When the host JNI library is absent (e.g. non-Linux host), loadError must be populated;
        // regardless of host JNI availability, injected nativeAvailable={ false } tests the error path.
        if (!NativeExtractor.isAvailable) {
            assertNotNull(NativeExtractor.loadError)
        }

        val err = assertThrows(IOException::class.java) {
            downloader.extractArchive(
                archiveFile = zstFile,
                staging = staging,
                nativeAvailable = { false },
                nativeExtract = { _, _, _, _, _ -> invoked.set(true) },
            )
        }
        assertFalse(invoked.get())
        assertTrue(err.message.orEmpty().contains("libfeather_extract.so"))
        assertTrue(err.message.orEmpty().contains("unavailable", ignoreCase = true))
    }

    @Test
    fun extractArchiveKeepsTarXzAndTarGzBackwardsCompatible() {
        val tarBytes = singleFileTar("hello.txt", "feather-v2.4-compat".toByteArray(Charsets.UTF_8))

        val xzFile = File(tempDir, "rootfs-compat.tar.xz")
        FileOutputStream(xzFile).use { fos ->
            XZOutputStream(fos, LZMA2Options(1)).use { xzOut ->
                xzOut.write(tarBytes)
            }
        }
        val stagingXz = File(tempDir, "staging-xz")
        val xzProgress = mutableListOf<Pair<Long, Long>>()
        downloader.extractArchive(
            archiveFile = xzFile,
            staging = stagingXz,
            onExtractProgress = { done, total -> xzProgress += done to total },
            nativeAvailable = { false },
        )
        assertEquals("feather-v2.4-compat", File(stagingXz, "hello.txt").readText())
        assertEquals(xzFile.length() to xzFile.length(), xzProgress.last())

        val gzFile = File(tempDir, "rootfs-compat.tar.gz")
        FileOutputStream(gzFile).use { fos ->
            GZIPOutputStream(fos).use { gzOut ->
                gzOut.write(tarBytes)
            }
        }
        val stagingGz = File(tempDir, "staging-gz")
        val gzProgress = mutableListOf<Pair<Long, Long>>()
        downloader.extractArchive(
            archiveFile = gzFile,
            staging = stagingGz,
            onExtractProgress = { done, total -> gzProgress += done to total },
            nativeAvailable = { false },
        )
        assertEquals("feather-v2.4-compat", File(stagingGz, "hello.txt").readText())
        assertEquals(gzFile.length() to gzFile.length(), gzProgress.last())

        val unsupported = File(tempDir, "rootfs.tar.bz2").apply { writeBytes(byteArrayOf(1, 2, 3)) }
        val err = assertThrows(IOException::class.java) {
            downloader.extractArchive(archiveFile = unsupported, staging = File(tempDir, "staging-bz2"))
        }
        assertTrue(err.message.orEmpty().contains("Unsupported runtime archive format"))
    }

    @Test
    fun diagnosticsDirectoryStatsAndClearCompileCacheRespectSymlinks() {
        val rootfs = File(tempDir, "rootfs").apply { mkdirs() }
        val usrBin = File(rootfs, "usr/bin").apply { mkdirs() }
        File(usrBin, "node").writeBytes(ByteArray(128) { 1 })
        val cacheDir = File(rootfs, "root/.cache/node-compile-cache").apply { mkdirs() }
        File(cacheDir, "chunk-a.bin").writeBytes(ByteArray(1000) { 2 })
        val subCache = File(cacheDir, "nested").apply { mkdirs() }
        File(subCache, "chunk-b.bin").writeBytes(ByteArray(2500) { 3 })

        val outside = File(tempDir, "outside-secret").apply { mkdirs() }
        val secretFile = File(outside, "keep.txt").apply { writeBytes(ByteArray(4096) { 9 }) }

        // Symlinks inside rootfs & compile cache must never be double-counted or traversed on delete.
        Files.createSymbolicLink(File(rootfs, "bin").toPath(), Paths.get("usr/bin"))
        Files.createSymbolicLink(File(cacheDir, "escape").toPath(), outside.toPath())

        val rootStats = FeatherRuntimeController.computeDirectoryStats(rootfs)
        assertEquals(128L + 1000L + 2500L, rootStats.bytes)
        assertEquals(3, rootStats.files)

        val resolvedCache = FeatherRuntimeController.resolveCompileCacheDir(rootfs)
        assertNotNull(resolvedCache)
        val cacheStats = FeatherRuntimeController.computeDirectoryStats(resolvedCache!!)
        assertEquals(3500L, cacheStats.bytes)
        assertEquals(2, cacheStats.files)

        val freed = FeatherRuntimeController.clearCompileCacheInRootfs(rootfs)
        assertEquals(3500L, freed)
        assertTrue(cacheDir.isDirectory)
        assertEquals(0, cacheDir.listFiles()?.size ?: -1)
        assertEquals(0L, FeatherRuntimeController.computeDirectoryStats(cacheDir).bytes)
        assertEquals(4096L, secretFile.length())
        assertEquals(128L, File(usrBin, "node").length())

        // If node-compile-cache itself is replaced by a symlink, refuse to resolve or purge it.
        cacheDir.delete()
        Files.createSymbolicLink(cacheDir.toPath(), outside.toPath())
        assertNull(FeatherRuntimeController.resolveCompileCacheDir(rootfs))
        assertEquals(0L, FeatherRuntimeController.clearCompileCacheInRootfs(rootfs))
        assertEquals(4096L, secretFile.length())
    }

    @Test
    fun schema2FreshInstallAndDeltaEngineOnlyUpgradeSkipBaseDownloadCompletely() {
        val runtimeDir = File(tempDir, "schema2-rt")
        val baseTarGz = buildTarGz(
            listOf(
                "etc/os-release" to "Ubuntu 24.04.5 LTS\n".toByteArray(),
                "opt/node/bin/node" to "#!/bin/sh\necho v24.22.1\n".toByteArray(),
                "root/default.txt" to "base-home\n".toByteArray(),
                "data/ws/welcome.txt" to "base-ws\n".toByteArray(),
            ),
        )
        val engineV1TarGz = buildTarGz(
            listOf(
                "opt/dsh/cli.js" to "console.log('engine-v1');\n".toByteArray(),
                "opt/dsh-go/direct/preload.mjs" to "// preload-v1\n".toByteArray(),
                "usr/local/bin/dsh" to "#!/bin/sh\necho dsh-v1\n".toByteArray(),
            ),
        )
        val engineV2TarGz = buildTarGz(
            listOf(
                "opt/dsh/cli.js" to "console.log('engine-v2');\n".toByteArray(),
                "opt/dsh-go/direct/preload.mjs" to "// preload-v2\n".toByteArray(),
                "usr/local/bin/dsh" to "#!/bin/sh\necho dsh-v2\n".toByteArray(),
            ),
        )
        val baseSha = sha256(baseTarGz)
        val engineV1Sha = sha256(engineV1TarGz)
        val engineV2Sha = sha256(engineV2TarGz)

        val manifestV1Bytes = schema2ManifestBytes(
            version = "r17-fresh",
            baseAsset = "base-arm64-v8a.tar.gz",
            baseBytes = baseTarGz.size.toLong(),
            baseSha = baseSha,
            engineAsset = "engine-arm64-v8a.tar.gz",
            engineBytes = engineV1TarGz.size.toLong(),
            engineSha = engineV1Sha,
        )
        val manifestV1Sha = sha256(manifestV1Bytes)

        val manifestV2Bytes = schema2ManifestBytes(
            version = "r18-delta",
            baseAsset = "base-arm64-v8a.tar.gz",
            baseBytes = baseTarGz.size.toLong(),
            baseSha = baseSha,
            engineAsset = "engine-arm64-v8a.tar.gz",
            engineBytes = engineV2TarGz.size.toLong(),
            engineSha = engineV2Sha,
        )
        val manifestV2Sha = sha256(manifestV2Bytes)

        val baseDownloadCount = AtomicInteger(0)
        val engineDownloadCount = AtomicInteger(0)
        val activeEnginePayload = AtomicReference(engineV1TarGz)
        val activeManifestPayload = AtomicReference(manifestV1Bytes)

        withServer(
            configure = { server ->
                server.createContext("/manifest.json") { ex ->
                    serveRangePayload(ex, activeManifestPayload.get())
                }
                server.createContext("/base-arm64-v8a.tar.gz") { ex ->
                    baseDownloadCount.incrementAndGet()
                    serveRangePayload(ex, baseTarGz)
                }
                server.createContext("/engine-arm64-v8a.tar.gz") { ex ->
                    engineDownloadCount.incrementAndGet()
                    serveRangePayload(ex, activeEnginePayload.get())
                }
            },
        ) { baseUrl ->
            // 1. Fresh Schema-2 install downloads base + engine and writes base SHA-256 & extract stats.
            val freshDl = FeatherRuntimeDownloader(
                manifestUrl = "$baseUrl/manifest.json",
                manifestSha256 = manifestV1Sha,
                rootfsUrl = "$baseUrl/base-arm64-v8a.tar.gz",
                rootfsSha256 = baseSha,
                rootfsSizeBytes = (baseTarGz.size + engineV1TarGz.size).toLong(),
                baseSizeBytes = baseTarGz.size.toLong(),
                engineUrl = "$baseUrl/engine-arm64-v8a.tar.gz",
                engineSha256 = engineV1Sha,
                engineSizeBytes = engineV1TarGz.size.toLong(),
                segmentedThresholdBytes = Long.MAX_VALUE,
            )
            val dlProgress = mutableListOf<Pair<Long, Long>>()
            val exProgress = mutableListOf<Pair<Long, Long>>()
            val installedV1 = freshDl.installToDirectory(
                baseDir = runtimeDir,
                onDownloadProgress = { done, total -> dlProgress += done to total },
                onExtractProgress = { done, total -> exProgress += done to total },
                availableSpaceProvider = { Long.MAX_VALUE },
            )

            assertEquals(2, installedV1.schema)
            assertTrue(installedV1.isLayered)
            assertEquals(1, baseDownloadCount.get())
            assertEquals(1, engineDownloadCount.get())
            assertTrue(dlProgress.isNotEmpty())
            assertTrue(exProgress.isNotEmpty())

            val rootfs = FeatherRuntimeDownloader.rootfsDirInDir(runtimeDir)
            assertEquals("Ubuntu 24.04.5 LTS\n", File(rootfs, "etc/os-release").readText())
            assertEquals("console.log('engine-v1');\n", File(rootfs, "opt/dsh/cli.js").readText())
            assertEquals("// preload-v1\n", File(rootfs, "opt/dsh-go/direct/preload.mjs").readText())
            assertEquals("#!/bin/sh\necho dsh-v1\n", File(rootfs, "usr/local/bin/dsh").readText())
            assertEquals("r17-fresh", FeatherRuntimeDownloader.installedVersionInDir(runtimeDir))
            assertEquals(baseSha, FeatherRuntimeDownloader.installedBaseSha256InDir(runtimeDir))
            assertFalse("Temporary base archive must be deleted", File(runtimeDir, "base-arm64-v8a.tar.gz").exists())
            assertFalse("Temporary engine archive must be deleted", File(runtimeDir, "engine-arm64-v8a.tar.gz").exists())

            val statsV1 = FeatherRuntimeDownloader.loadExtractStatsInDir(runtimeDir)
            assertNotNull(statsV1)
            assertEquals(2, statsV1!!.runtimeSchemaVersion)
            assertFalse(statsV1.baseLayerCached)
            assertTrue(statsV1.lastExtractMs > 0L)
            assertTrue(statsV1.lastExtractBytes > 0L)

            // Add user files in /root and /data/ws that MUST survive delta engine upgrade.
            File(rootfs, "root/user-notes.txt").writeText("keep-me-home")
            File(rootfs, "data/ws/project.txt").writeText("keep-me-workspace")

            // 2. Delta engine-only upgrade (r17 -> r18, same baseSha, new engineV2Sha): baseDownloadCount MUST be 0!
            baseDownloadCount.set(0)
            engineDownloadCount.set(0)
            activeManifestPayload.set(manifestV2Bytes)
            activeEnginePayload.set(engineV2TarGz)

            val deltaDl = FeatherRuntimeDownloader(
                manifestUrl = "$baseUrl/manifest.json",
                manifestSha256 = manifestV2Sha,
                rootfsUrl = "$baseUrl/base-arm64-v8a.tar.gz",
                rootfsSha256 = baseSha,
                rootfsSizeBytes = (baseTarGz.size + engineV2TarGz.size).toLong(),
                baseSizeBytes = baseTarGz.size.toLong(),
                engineUrl = "$baseUrl/engine-arm64-v8a.tar.gz",
                engineSha256 = engineV2Sha,
                engineSizeBytes = engineV2TarGz.size.toLong(),
                segmentedThresholdBytes = Long.MAX_VALUE,
            )
            val installedV2 = deltaDl.installToDirectory(
                baseDir = runtimeDir,
                availableSpaceProvider = { Long.MAX_VALUE },
            )

            assertEquals("r18-delta", installedV2.runtimeVersion)
            assertEquals("Delta upgrade must skip downloading base archive", 0, baseDownloadCount.get())
            assertEquals("Delta upgrade must download only engine archive", 1, engineDownloadCount.get())
            assertEquals("console.log('engine-v2');\n", File(rootfs, "opt/dsh/cli.js").readText())
            assertEquals("// preload-v2\n", File(rootfs, "opt/dsh-go/direct/preload.mjs").readText())
            assertEquals("#!/bin/sh\necho dsh-v2\n", File(rootfs, "usr/local/bin/dsh").readText())
            assertEquals("Ubuntu 24.04.5 LTS\n", File(rootfs, "etc/os-release").readText())
            assertEquals("keep-me-home", File(rootfs, "root/user-notes.txt").readText())
            assertEquals("keep-me-workspace", File(rootfs, "data/ws/project.txt").readText())
            assertEquals("r18-delta", FeatherRuntimeDownloader.installedVersionInDir(runtimeDir))
            assertEquals(baseSha, FeatherRuntimeDownloader.installedBaseSha256InDir(runtimeDir))
            assertFalse(File(rootfs, "opt/dsh.old").exists())
            assertFalse(File(rootfs, "opt/dsh-go.old").exists())
            assertFalse(File(rootfs, "usr/local/bin/dsh.old").exists())
            assertFalse(File(runtimeDir, "engine.staging").exists())

            val statsV2 = FeatherRuntimeDownloader.loadExtractStatsInDir(runtimeDir)
            assertNotNull(statsV2)
            assertEquals(2, statsV2!!.runtimeSchemaVersion)
            assertTrue("Delta upgrade must record baseLayerCached=true", statsV2.baseLayerCached)
        }
    }

    @Test
    fun schema1BackwardsCompatibleInstallAndFusedNativeStatsPersistenceWorkCleanly() {
        val runtimeDir = File(tempDir, "schema1-rt")
        runtimeDir.mkdirs()
        // Pre-seed stale Schema-2 base marker to verify Schema-1 install cleans it up.
        FeatherRuntimeDownloader.baseSha256FileInDir(runtimeDir).writeText("${"a".repeat(64)}\n")

        val rootfsTarGz = buildTarGz(
            listOf(
                "etc/hello.txt" to "schema1-ok\n".toByteArray(),
                "opt/dsh/cli.js" to "console.log('s1');\n".toByteArray(),
            ),
        )
        val rootfsSha = sha256(rootfsTarGz)
        val manifestBytes = """
            {
              "schema": 1,
              "runtimeVersion": "r16-compat",
              "abi": "arm64-v8a",
              "rootfs": "rootfs-arm64-v8a.tar.gz",
              "rootfsFormat": "tar.gz",
              "rootfsSha256": "$rootfsSha",
              "rootfsBytes": ${rootfsTarGz.size},
              "uncompressedBytes": 4096,
              "dshVersion": "0.2.2-rc.1",
              "nodeVersion": "24.22.1",
              "launch": { "argv": [], "env": {} }
            }
        """.trimIndent().toByteArray(Charsets.UTF_8)
        val manifestSha = sha256(manifestBytes)

        withServer(
            configure = { server ->
                server.createContext("/manifest.json") { ex -> serveRangePayload(ex, manifestBytes) }
                server.createContext("/rootfs-arm64-v8a.tar.gz") { ex -> serveRangePayload(ex, rootfsTarGz) }
            },
        ) { baseUrl ->
            val dl = FeatherRuntimeDownloader(
                manifestUrl = "$baseUrl/manifest.json",
                manifestSha256 = manifestSha,
                rootfsUrl = "$baseUrl/rootfs-arm64-v8a.tar.gz",
                rootfsSha256 = rootfsSha,
                rootfsSizeBytes = rootfsTarGz.size.toLong(),
                segmentedThresholdBytes = Long.MAX_VALUE,
            )
            val manifest = dl.installToDirectory(
                baseDir = runtimeDir,
                availableSpaceProvider = { Long.MAX_VALUE },
            )
            assertEquals(1, manifest.schema)
            assertFalse(manifest.isLayered)
            assertEquals("r16-compat", FeatherRuntimeDownloader.installedVersionInDir(runtimeDir))
            assertNull("Schema-1 install must clear stale rootfs.base.sha256", FeatherRuntimeDownloader.installedBaseSha256InDir(runtimeDir))
            assertEquals("schema1-ok\n", File(FeatherRuntimeDownloader.rootfsDirInDir(runtimeDir), "etc/hello.txt").readText())
            val stats = FeatherRuntimeDownloader.loadExtractStatsInDir(runtimeDir)
            assertNotNull(stats)
            assertEquals(1, stats!!.runtimeSchemaVersion)
            assertFalse(stats.baseLayerCached)
        }

        // Also verify Schema-2 .tar.zst forwards expectedSha256Hex to nativeExtractVerified and sums telemetry.
        val zstDir = File(tempDir, "schema2-zst-telemetry")
        val baseFakeZst = samplePayload(4096)
        val engineFakeZst = samplePayload(2048)
        val baseZstSha = sha256(baseFakeZst)
        val engineZstSha = sha256(engineFakeZst)
        val zstManifestBytes = schema2ManifestBytes(
            version = "r17-zst-stats",
            baseAsset = "base-arm64-v8a.tar.zst",
            baseBytes = baseFakeZst.size.toLong(),
            baseSha = baseZstSha,
            engineAsset = "engine-arm64-v8a.tar.zst",
            engineBytes = engineFakeZst.size.toLong(),
            engineSha = engineZstSha,
        )
        val verifiedShas = mutableListOf<String?>()

        withServer(
            configure = { server ->
                server.createContext("/manifest.json") { ex -> serveRangePayload(ex, zstManifestBytes) }
                server.createContext("/base-arm64-v8a.tar.zst") { ex -> serveRangePayload(ex, baseFakeZst) }
                server.createContext("/engine-arm64-v8a.tar.zst") { ex -> serveRangePayload(ex, engineFakeZst) }
            },
        ) { baseUrl ->
            val dl = FeatherRuntimeDownloader(
                manifestUrl = "$baseUrl/manifest.json",
                manifestSha256 = sha256(zstManifestBytes),
                rootfsUrl = "$baseUrl/base-arm64-v8a.tar.zst",
                rootfsSha256 = baseZstSha,
                rootfsSizeBytes = (baseFakeZst.size + engineFakeZst.size).toLong(),
                baseSizeBytes = baseFakeZst.size.toLong(),
                engineUrl = "$baseUrl/engine-arm64-v8a.tar.zst",
                engineSha256 = engineZstSha,
                engineSizeBytes = engineFakeZst.size.toLong(),
                segmentedThresholdBytes = Long.MAX_VALUE,
            )
            dl.installToDirectory(
                baseDir = zstDir,
                nativeAvailable = { true },
                nativeWorkers = { 4 },
                nativeExtractVerified = { file, dest, expectedSha, _, _, onProgress ->
                    verifiedShas += expectedSha
                    onProgress(file.length(), file.length(), 100L)
                    if (file.name.startsWith("base-")) {
                        File(dest, "etc/base.ok").apply { parentFile?.mkdirs(); writeText("base") }
                        FeatherRuntimeDownloader.ArchiveExtractMetrics(
                            elapsedMs = 1200L,
                            extractedBytes = 400_000_000L,
                            entriesExtracted = 9_500L,
                        )
                    } else {
                        File(dest, "opt/dsh/cli.js").apply { parentFile?.mkdirs(); writeText("engine") }
                        FeatherRuntimeDownloader.ArchiveExtractMetrics(
                            elapsedMs = 450L,
                            extractedBytes = 150_000_000L,
                            entriesExtracted = 3_200L,
                        )
                    }
                },
                availableSpaceProvider = { Long.MAX_VALUE },
            )
        }

        assertEquals(listOf<String?>(baseZstSha, engineZstSha), verifiedShas)
        val zstStats = FeatherRuntimeDownloader.loadExtractStatsInDir(zstDir)
        assertNotNull(zstStats)
        assertEquals(1650L, zstStats!!.lastExtractMs)
        assertEquals(550_000_000L, zstStats.lastExtractBytes)
        assertEquals(12_700L, zstStats.lastExtractEntries)
        assertEquals(2, zstStats.runtimeSchemaVersion)
        assertFalse(zstStats.baseLayerCached)
    }

    @Test
    fun schema2PipeliningDeletesBaseBeforeDownloadingEngineAndFailsFastOnNativeChecksumMismatch() {
        val baseTarGz = buildTarGz(
            listOf(
                "etc/os-release" to "Ubuntu 24.04.5 LTS\n".toByteArray(),
                "opt/node/bin/node" to "#!/bin/sh\necho node\n".toByteArray(),
            ),
        )
        val engineTarGz = buildTarGz(
            listOf(
                "opt/dsh/cli.js" to "console.log('engine');\n".toByteArray(),
                "usr/local/bin/dsh" to "#!/bin/sh\necho dsh\n".toByteArray(),
            ),
        )
        val baseSha = sha256(baseTarGz)
        val engineSha = sha256(engineTarGz)
        val manifestBytes = schema2ManifestBytes(
            version = "r17-pipelined",
            baseAsset = "base-arm64-v8a.tar.gz",
            baseBytes = baseTarGz.size.toLong(),
            baseSha = baseSha,
            engineAsset = "engine-arm64-v8a.tar.gz",
            engineBytes = engineTarGz.size.toLong(),
            engineSha = engineSha,
        )

        val runtimeDir = File(tempDir, "pipelined-rt")
        val baseArchiveExistedWhenEngineStarted = AtomicBoolean(true)
        val baseExtractedWhenEngineStarted = AtomicBoolean(false)

        withServer(
            configure = { server ->
                server.createContext("/manifest.json") { ex -> serveRangePayload(ex, manifestBytes) }
                server.createContext("/base-arm64-v8a.tar.gz") { ex -> serveRangePayload(ex, baseTarGz) }
                server.createContext("/engine-arm64-v8a.tar.gz") { ex ->
                    // By the time engine starts downloading, base archive MUST already be extracted and deleted!
                    baseArchiveExistedWhenEngineStarted.set(File(runtimeDir, "base-arm64-v8a.tar.gz").exists())
                    baseExtractedWhenEngineStarted.set(File(runtimeDir, "staging/etc/os-release").isFile)
                    serveRangePayload(ex, engineTarGz)
                }
            },
        ) { baseUrl ->
            FeatherRuntimeDownloader(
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
            ).installToDirectory(
                baseDir = runtimeDir,
                availableSpaceProvider = { Long.MAX_VALUE },
            )
        }

        assertFalse(
            "Base temp archive must be deleted before engine download begins",
            baseArchiveExistedWhenEngineStarted.get(),
        )
        assertTrue(
            "Base layer must already be extracted into staging before engine download begins",
            baseExtractedWhenEngineStarted.get(),
        )

        // 2. Corrupt base .tar.zst skips Java double-hash (skipSha256Verification=true) and fails fast in native extractor
        //    BEFORE engine is ever downloaded!
        val badBasePayload = samplePayload(4096)
        val expectedBaseSha = "a".repeat(64)
        val engineZstPayload = samplePayload(2048)
        val engineZstSha = sha256(engineZstPayload)
        val zstManifest = schema2ManifestBytes(
            version = "r17-zst-failfast",
            baseAsset = "base-arm64-v8a.tar.zst",
            baseBytes = badBasePayload.size.toLong(),
            baseSha = expectedBaseSha,
            engineAsset = "engine-arm64-v8a.tar.zst",
            engineBytes = engineZstPayload.size.toLong(),
            engineSha = engineZstSha,
        )
        val failFastDir = File(tempDir, "pipelined-failfast")
        val engineRequests = AtomicInteger(0)
        val nativeExtractInvocations = AtomicInteger(0)

        withServer(
            configure = { server ->
                server.createContext("/manifest.json") { ex -> serveRangePayload(ex, zstManifest) }
                server.createContext("/base-arm64-v8a.tar.zst") { ex -> serveRangePayload(ex, badBasePayload) }
                server.createContext("/engine-arm64-v8a.tar.zst") { ex ->
                    engineRequests.incrementAndGet()
                    serveRangePayload(ex, engineZstPayload)
                }
            },
        ) { baseUrl ->
            val err = assertThrows(IOException::class.java) {
                FeatherRuntimeDownloader(
                    manifestUrl = "$baseUrl/manifest.json",
                    manifestSha256 = sha256(zstManifest),
                    rootfsUrl = "$baseUrl/base-arm64-v8a.tar.zst",
                    rootfsSha256 = expectedBaseSha,
                    rootfsSizeBytes = (badBasePayload.size + engineZstPayload.size).toLong(),
                    baseSizeBytes = badBasePayload.size.toLong(),
                    engineUrl = "$baseUrl/engine-arm64-v8a.tar.zst",
                    engineSha256 = engineZstSha,
                    engineSizeBytes = engineZstPayload.size.toLong(),
                    segmentedThresholdBytes = Long.MAX_VALUE,
                ).installToDirectory(
                    baseDir = failFastDir,
                    nativeAvailable = { true },
                    nativeExtractVerified = { file, _, expectedSha, _, _, _ ->
                        nativeExtractInvocations.incrementAndGet()
                        val actual = sha256(file.readBytes())
                        if (expectedSha != null && !expectedSha.equals(actual, ignoreCase = true)) {
                            throw IOException("Archive SHA-256 mismatch: expected $expectedSha, got $actual")
                        }
                        FeatherRuntimeDownloader.ArchiveExtractMetrics(1L, file.length(), 1L)
                    },
                    availableSpaceProvider = { Long.MAX_VALUE },
                )
            }
            assertTrue(err.message.orEmpty().contains("SHA-256 mismatch"))
        }

        assertEquals("Native extractor must be called to verify base .tar.zst once", 1, nativeExtractInvocations.get())
        assertEquals("Corrupt base must fail fast before downloading engine", 0, engineRequests.get())
        assertFalse(File(failFastDir, "base-arm64-v8a.tar.zst").exists())
        assertFalse(File(failFastDir, "staging").exists())
    }

    @Test
    fun skipSha256VerificationPreservesPartStateResumeBindingAndKeepAliveChunkReuse() {
        val chunkSize = 16 * 1024
        val payload = samplePayload(chunkSize * 6 + 99) // 7 chunks (0..6)
        val expectedSha = sha256(payload)
        val segDownloader = FeatherRuntimeDownloader(
            segmentedThresholdBytes = 32 * 1024L,
            segmentSizeBytes = chunkSize.toLong(),
            maxSegmentWorkers = 3,
        )
        val target = File(tempDir, "base-skip-sha.tar.zst")
        val part = File(tempDir, "${target.name}.part")
        val state = FeatherRuntimeDownloader.segmentStateFile(part)

        // Pre-populate chunks 0 and 1 with matching expectedSha in .part.state.
        val partialBytes = ByteArray(payload.size)
        val preCompleted = booleanArrayOf(true, true, false, false, false, false, false)
        for (idx in 0..1) {
            val start = idx * chunkSize
            System.arraycopy(payload, start, partialBytes, start, chunkSize)
        }
        part.writeBytes(partialBytes)
        FeatherRuntimeDownloader.persistSegmentState(
            stateFile = state,
            totalBytes = payload.size.toLong(),
            segmentSize = chunkSize.toLong(),
            etag = "\"etag-skip-sha\"",
            expectedSha256 = expectedSha,
            completed = preCompleted,
        )

        val fetchedRanges = CopyOnWriteArrayList<String>()
        withServer(
            configure = { server ->
                server.createContext("/base.tar.zst") { ex ->
                    if (ex.method == "GET") {
                        ex.requestHeaders.getFirst("Range")?.let { fetchedRanges += it }
                    }
                    serveRangePayload(ex, payload, advertiseRanges = true, etag = "\"etag-skip-sha\"")
                }
            },
        ) { baseUrl ->
            segDownloader.downloadFile(
                urlString = "$baseUrl/base.tar.zst",
                targetFile = target,
                expectedSha256 = expectedSha,
                fallbackTotalBytes = payload.size.toLong(),
                onProgress = { _, _ -> },
                resumable = true,
                skipSha256Verification = true,
            )
        }

        // Only chunks 2..6 (5 chunks) should have been fetched because .part.state matched expectedSha.
        assertEquals(5, fetchedRanges.size)
        assertFalse(fetchedRanges.contains("bytes=0-${chunkSize - 1}"))
        assertTrue(target.isFile)
        assertFalse(part.exists())
        assertFalse(state.exists())
        assertArrayEquals(payload, target.readBytes())

        // Changing expectedSha must invalidate .part.state even when skipSha256Verification=true (downloads all 7 chunks).
        target.delete()
        part.writeBytes(partialBytes)
        FeatherRuntimeDownloader.persistSegmentState(
            stateFile = state,
            totalBytes = payload.size.toLong(),
            segmentSize = chunkSize.toLong(),
            etag = "\"etag-skip-sha\"",
            expectedSha256 = "0".repeat(64),
            completed = preCompleted,
        )
        val fullRefetchRanges = CopyOnWriteArrayList<String>()
        withServer(
            configure = { server ->
                server.createContext("/base.tar.zst") { ex ->
                    if (ex.method == "GET") {
                        ex.requestHeaders.getFirst("Range")?.let { fullRefetchRanges += it }
                    }
                    serveRangePayload(ex, payload, advertiseRanges = true, etag = "\"etag-skip-sha\"")
                }
            },
        ) { baseUrl ->
            segDownloader.downloadFile(
                urlString = "$baseUrl/base.tar.zst",
                targetFile = target,
                expectedSha256 = expectedSha,
                fallbackTotalBytes = payload.size.toLong(),
                onProgress = { _, _ -> },
                resumable = true,
                skipSha256Verification = true,
            )
        }
        assertEquals(7, fullRefetchRanges.size)
        assertArrayEquals(payload, target.readBytes())
    }

    private fun schema2ManifestBytes(
        version: String,
        baseAsset: String,
        baseBytes: Long,
        baseSha: String,
        engineAsset: String,
        engineBytes: Long,
        engineSha: String,
    ): ByteArray {
        val format = when {
            baseAsset.endsWith(".tar.zst") -> "tar.zst"
            baseAsset.endsWith(".tar.xz") -> "tar.xz"
            else -> "tar.gz"
        }
        return """
            {
              "schema": 2,
              "runtimeVersion": "$version",
              "abi": "arm64-v8a",
              "dshVersion": "0.2.2-rc.1",
              "nodeVersion": "24.22.1",
              "rootfsFormat": "$format",
              "archives": [
                {
                  "role": "base",
                  "asset": "$baseAsset",
                  "bytes": $baseBytes,
                  "sha256": "$baseSha",
                  "uncompressedBytes": ${baseBytes * 2}
                },
                {
                  "role": "engine",
                  "asset": "$engineAsset",
                  "bytes": $engineBytes,
                  "sha256": "$engineSha",
                  "uncompressedBytes": ${engineBytes * 2}
                }
              ],
              "launch": { "argv": [], "env": {} }
            }
        """.trimIndent().toByteArray(Charsets.UTF_8)
    }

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
            writeOctal(0b110_100_100L, 100, 8) // 0644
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

    private fun singleFileTar(name: String, content: ByteArray): ByteArray {
        val header = ByteArray(512)
        val nameBytes = name.toByteArray(Charsets.UTF_8)
        System.arraycopy(nameBytes, 0, header, 0, nameBytes.size)
        fun writeOctal(value: Long, offset: Int, width: Int) {
            val formatted = java.lang.Long.toOctalString(value).padStart(width - 1, '0')
            val bytes = formatted.toByteArray(Charsets.US_ASCII)
            System.arraycopy(bytes, 0, header, offset, bytes.size)
            header[offset + width - 1] = 0
        }
        writeOctal(0b110_100_100L, 100, 8) // 0644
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

        val out = ByteArrayOutputStream()
        out.write(header)
        out.write(content)
        val pad = (512 - (content.size % 512)) % 512
        if (pad > 0) out.write(ByteArray(pad))
        out.write(ByteArray(1024)) // EOF two zero blocks
        return out.toByteArray()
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

    private fun serveRangePayload(
        exchange: MiniHttpExchange,
        payload: ByteArray,
        advertiseRanges: Boolean = false,
        etag: String? = null,
    ) {
        if (advertiseRanges) {
            exchange.responseHeaders.set("Accept-Ranges", "bytes")
        }
        if (etag != null) {
            exchange.responseHeaders.set("ETag", etag)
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
            exchange.responseHeaders.set(
                "Content-Range",
                "bytes $startInt-$endInt/${payload.size}",
            )
            exchange.sendResponseHeaders(206, length.toLong())
            exchange.responseBody.use { out ->
                out.write(payload, startInt, length)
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
                302 -> "Found"
                403 -> "Forbidden"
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
                val parts = requestLine.split(' ')
                val method = parts.getOrNull(0)?.uppercase() ?: "GET"
                val path = parts.getOrNull(1)?.substringBefore('?') ?: "/"
                val reqHeaders = MiniHeaders()
                while (true) {
                    val line = reader.readLine() ?: break
                    if (line.isEmpty()) break
                    val colon = line.indexOf(':')
                    if (colon > 0) {
                        reqHeaders.set(line.substring(0, colon).trim(), line.substring(colon + 1).trim())
                    }
                }
                val exchange = MiniHttpExchange(socket, method, reqHeaders)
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
