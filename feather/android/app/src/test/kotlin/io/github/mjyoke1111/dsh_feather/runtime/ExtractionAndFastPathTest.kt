package io.github.mjyoke1111.dsh_feather.runtime

import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.nio.file.attribute.PosixFilePermissions
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.tukaani.xz.LZMA2Options
import org.tukaani.xz.SeekableInputStream
import org.tukaani.xz.XZOutputStream

class ExtractionAndFastPathTest {

    private lateinit var tempDir: File

    @Before
    fun setUp() {
        tempDir = Files.createTempDirectory("feather-extract-fastpath-").toFile()
    }

    @After
    fun tearDown() {
        FeatherRuntimeDownloader.deleteRecursivelySafely(tempDir)
    }

    @Test
    fun parallelXzWorkerCountScalesCorrectly() {
        assertEquals(2, ParallelXZInputStream.workerCount(1))
        assertEquals(2, ParallelXZInputStream.workerCount(2))
        assertEquals(3, ParallelXZInputStream.workerCount(3))
        assertEquals(4, ParallelXZInputStream.workerCount(4))
        assertEquals(4, ParallelXZInputStream.workerCount(8))
        assertEquals(4, ParallelXZInputStream.workerCount(16))

        val sixGib = 6L * 1024L * 1024L * 1024L
        assertEquals(4, ParallelXZInputStream.workerCount(4, sixGib))
        assertEquals(6, ParallelXZInputStream.workerCount(6, sixGib))
        assertEquals(6, ParallelXZInputStream.workerCount(8, sixGib))
        assertEquals(4, ParallelXZInputStream.workerCount(8, sixGib - 1L))
    }

    @Test
    fun parallelXzMultiBlockRoundTripWithAndWithoutHeaderProbe() {
        val blocks = listOf(
            patternBytes(64 * 1024, seed = 1),
            patternBytes(64 * 1024, seed = 2),
            patternBytes(64 * 1024, seed = 3),
            patternBytes(64 * 1024, seed = 4),
            patternBytes(64 * 1024, seed = 5),
            patternBytes(19 * 1024 + 137, seed = 6),
        )
        val expected = concat(blocks)
        val compressed = buildMultiBlockXz(blocks)

        // Multi-worker parallel decode with header probing enabled.
        val progressProbed = mutableListOf<Long>()
        val decodedProbed = ParallelXZInputStream.open(
            factory = { SeekableByteArrayInputStream(compressed) },
            onProgress = { progressProbed += it },
            probeHeaders = true,
            workersCount = 4,
        ).use { it.readBytes() }
        assertArrayEquals(expected, decodedProbed)
        assertTrue(progressProbed.isNotEmpty())
        assertEquals(compressed.size.toLong(), progressProbed.last())

        // Multi-worker parallel decode with header probing skipped (SHA-256 already verified).
        val progressFast = mutableListOf<Long>()
        val decodedFast = ParallelXZInputStream.open(
            factory = { SeekableByteArrayInputStream(compressed) },
            onProgress = { progressFast += it },
            probeHeaders = false,
            workersCount = 4,
        ).use { it.readBytes() }
        assertArrayEquals(expected, decodedFast)
        assertTrue(progressFast.isNotEmpty())
        assertEquals(compressed.size.toLong(), progressFast.last())

        // File-backed openFile with probeHeaders = false.
        val xzFile = File(tempDir, "multi.xz").apply { writeBytes(compressed) }
        val decodedFile = ParallelXZInputStream.openFile(
            file = xzFile,
            probeHeaders = false,
            workersCount = 4,
        ).use { it.readBytes() }
        assertArrayEquals(expected, decodedFile)

        // Single-worker fallback to sequential decoding.
        val decodedSequential = ParallelXZInputStream.open(
            factory = { SeekableByteArrayInputStream(compressed) },
            probeHeaders = false,
            workersCount = 1,
        ).use { it.readBytes() }
        assertArrayEquals(expected, decodedSequential)

        // Fewer blocks than workers clamps worker count cleanly.
        val twoBlocks = listOf(patternBytes(32 * 1024, seed = 11), patternBytes(12 * 1024, seed = 12))
        val twoBlockXz = buildMultiBlockXz(twoBlocks)
        val decodedTwo = ParallelXZInputStream.open(
            factory = { SeekableByteArrayInputStream(twoBlockXz) },
            probeHeaders = false,
            workersCount = 4,
        ).use { it.readBytes() }
        assertArrayEquals(concat(twoBlocks), decodedTwo)

        // Single-block archive falls back to sequential cleanly.
        val singleBlock = patternBytes(20 * 1024, seed = 21)
        val singleBlockXz = buildMultiBlockXz(listOf(singleBlock))
        val decodedSingle = ParallelXZInputStream.open(
            factory = { SeekableByteArrayInputStream(singleBlockXz) },
            probeHeaders = false,
            workersCount = 4,
        ).use { it.readBytes() }
        assertArrayEquals(singleBlock, decodedSingle)
    }

    @Test
    fun tarExtractorHandlesRepeatedDirectoriesAndSparseZeroHoleFiles() {
        val extractRoot = File(tempDir, "rootfs").apply { mkdirs() }
        // Build a 20 KiB payload containing two aligned 4 KiB all-zero pages in the middle
        // and an aligned 4 KiB all-zero page at the end to exercise sparse-hole skipping and tail sizing.
        val sparseData = ByteArray(20 * 1024)
        for (i in 0 until 4096) sparseData[i] = ((i * 7 + 3) and 0xFF).toByte()
        // Pages 1 & 2 (4096..12287) remain zero.
        for (i in 12288 until 13000) sparseData[i] = ((i * 13 + 5) and 0xFF).toByte()
        // Page 4 (16384..20479) remains zero.

        val tarBytes = buildTar(
            listOf(
                TarSpec.dir("usr"),
                TarSpec.dir("usr/bin"),
                TarSpec.file("usr/bin/a.txt", "first-version".toByteArray()),
                TarSpec.file("usr/bin/b.txt", "second".toByteArray()),
                TarSpec.file("usr/bin/c.txt", "third".toByteArray()),
                // Overwrite an already-written file to test writtenPaths hit -> safe delete/rewrite.
                TarSpec.file("usr/bin/a.txt", "updated-version".toByteArray()),
                TarSpec.file("usr/lib/sparse.bin", sparseData),
            ),
        )

        TarExtractor(extractRoot).extractDecoded(ByteArrayInputStream(tarBytes))

        assertEquals("updated-version", File(extractRoot, "usr/bin/a.txt").readText())
        assertEquals("second", File(extractRoot, "usr/bin/b.txt").readText())
        assertEquals("third", File(extractRoot, "usr/bin/c.txt").readText())
        val extractedSparse = File(extractRoot, "usr/lib/sparse.bin")
        assertEquals(sparseData.size.toLong(), extractedSparse.length())
        assertArrayEquals(sparseData, extractedSparse.readBytes())
    }

    @Test
    fun tarExtractorRejectsPathTraversalAndSymlinkEscapeAfterCacheWarmup() {
        val extractRoot = File(tempDir, "rootfs").apply { mkdirs() }
        val outsideDir = File(tempDir, "outside").apply { mkdirs() }
        val absOutsideDir = File(tempDir, "outside-abs").apply { mkdirs() }
        val absEscapeName = "feather-escape-${System.nanoTime()}.txt"

        val tarBytes = buildTar(
            listOf(
                // Path traversal attempts must be rejected.
                TarSpec.file("../escape.txt", "nope".toByteArray()),
                TarSpec.file("deep/../../escape2.txt", "nope".toByteArray()),
                // Warm verifiedParents & createdDirs caches for `sub`.
                TarSpec.dir("sub"),
                TarSpec.file("sub/legit.txt", "inside".toByteArray()),
                // Replace `sub` with a symlink pointing outside extractRoot; MUST invalidate verifiedParents!
                TarSpec.symlink("sub", outsideDir.absolutePath),
                TarSpec.file("sub/pwned.txt", "escaped!".toByteArray()),
                // Direct absolute symlink outside extractRoot must also reject child writes.
                TarSpec.symlink("subabs", absOutsideDir.absolutePath),
                TarSpec.file("subabs/$absEscapeName", "escaped-abs!".toByteArray()),
                // Normal extraction inside root continues working after cache clear.
                TarSpec.file("safe/ok.txt", "clean".toByteArray()),
            ),
        )

        TarExtractor(extractRoot).extractDecoded(ByteArrayInputStream(tarBytes))

        assertFalse(File(tempDir, "escape.txt").exists())
        assertFalse(File(tempDir, "escape2.txt").exists())
        assertFalse(File(outsideDir, "pwned.txt").exists())
        assertFalse(File(absOutsideDir, absEscapeName).exists())
        assertTrue(Files.isSymbolicLink(File(extractRoot, "sub").toPath()))
        assertTrue(Files.isSymbolicLink(File(extractRoot, "subabs").toPath()))
        assertEquals("clean", File(extractRoot, "safe/ok.txt").readText())
    }

    @Test
    fun logRedactorFastPathRedactsAllSecretsAndPreservesBenignLines() {
        val redactor = FeatherLogRedactor()

        // Benign lines (no trigger characters and partial non-secret triggers) remain intact.
        val benignLines = listOf(
            "DSH Feather engine started cleanly",
            "listening on http://127.0.0.1:3080/health",
            "worker-1 completed task_42 in 12ms",
            "status=ok mode:direct",
        )
        for (line in benignLines) {
            assertEquals(line, redactor.redactLine(line))
        }

        // Query tokens.
        assertEquals(
            "http://127.0.0.1:3080/?token=•••",
            redactor.redactLine("http://127.0.0.1:3080/?token=abc123XYZ_99"),
        )
        assertEquals(
            "access_token=•••",
            redactor.redactLine("access_token=superSecretToken"),
        )

        // Provider API keys (sk-, ghp_, AIza, AKIA, ASIA, JWT) — assembled dynamically so
        // static secret scanners (GitHub Secret Scanning / push protection) never flag fixtures.
        val fakeOpenAiKey = listOf("sk", "proj1234567890abcdef").joinToString("-")
        val fakeGithubToken = listOf("ghp", "1234567890abcdefghijklmnopqrstuvwxyz").joinToString("_")
        val fakeGoogleKey = listOf("AIza", "Sy", "Test-Key_", "0".repeat(24)).joinToString("")
        val fakeAwsAccessKey = listOf("AKIA", "TEST000000000001").joinToString("")
        val fakeAwsSessionKey = listOf("ASIA", "TEST000000000002").joinToString("")
        val fakeJwt = listOf(
            "eyJ" + "hbGciOiJIUzI1NiJ9",
            "eyJ" + "zdWIiOiIxMjM0NTY3ODkwIn0",
            "sig" + "0".repeat(21),
        ).joinToString(".")
        assertEquals(
            "key sk-••• loaded",
            redactor.redactLine("key $fakeOpenAiKey loaded"),
        )
        assertEquals(
            "gh ••• ok",
            redactor.redactLine("gh $fakeGithubToken ok"),
        )
        assertEquals(
            "google •••",
            redactor.redactLine("google $fakeGoogleKey"),
        )
        assertEquals(
            "aws •••",
            redactor.redactLine("aws $fakeAwsAccessKey"),
        )
        assertEquals(
            "aws •••",
            redactor.redactLine("aws $fakeAwsSessionKey"),
        )
        assertEquals(
            "jwt •••",
            redactor.redactLine("jwt $fakeJwt"),
        )

        // Bearer / Basic authorization headers.
        assertEquals(
            "Header: Bearer •••",
            redactor.redactLine("Header: Bearer secret.token-value"),
        )
        assertEquals(
            "Header: Basic •••",
            redactor.redactLine("Header: Basic dXNlcjpwYXNz"),
        )

        // URL embedded password.
        assertEquals(
            "proxy https://alice:•••@example.com/api",
            redactor.redactLine("proxy https://alice:s3cr3tPass@example.com/api"),
        )

        // Secret key=value / key: value assignments.
        assertEquals(
            "api_key=•••",
            redactor.redactLine("api_key=myTopSecretValue"),
        )
        assertEquals(
            "password: \"•••\"",
            redactor.redactLine("password: \"hunter2\""),
        )

        // ANSI escape stripping combined with token redaction.
        assertEquals(
            "ready http://127.0.0.1:3080/?token=•••",
            redactor.redactLine("\u001B[32mready\u001B[0m http://127.0.0.1:3080/?token=xyz789"),
        )

        // Multi-line PEM private key masking (headers assembled dynamically to avoid scanner hits).
        val rsaBegin = listOf("-----BEGIN", "RSA PRIVATE KEY-----").joinToString(" ")
        val rsaEnd = listOf("-----END", "RSA PRIVATE KEY-----").joinToString(" ")
        assertEquals(
            rsaBegin,
            redactor.redactLine(rsaBegin),
        )
        assertEquals("•••", redactor.redactLine("MIIE" + "pAIBAAKCAQEAsecretBodyLineOne"))
        assertEquals("•••", redactor.redactLine("secretBodyLineTwoWithoutMarkers"))
        assertEquals(
            rsaEnd,
            redactor.redactLine(rsaEnd),
        )
        assertEquals(
            "normal line after key",
            redactor.redactLine("normal line after key"),
        )

        // Single-line PEM private key masking.
        val pemBegin = listOf("-----BEGIN", "PRIVATE KEY-----").joinToString(" ")
        val pemEnd = listOf("-----END", "PRIVATE KEY-----").joinToString(" ")
        assertEquals(
            "prefix ••• suffix",
            redactor.redactLine("prefix ${pemBegin}abc123${pemEnd} suffix"),
        )

        // JSON "token", access_token:, and Cookie: dsh-auth-... redaction.
        assertEquals(
            """{"token": "•••", "ok": true}""",
            redactor.redactLine("""{"token": "launchSecretToken999", "ok": true}"""),
        )
        assertEquals(
            """{"launch_token":"•••"}""",
            redactor.redactLine("""{"launch_token":"abc_XYZ_123"}"""),
        )
        assertEquals(
            "access_token: •••",
            redactor.redactLine("access_token: superSecretAccessToken42"),
        )
        assertEquals(
            "Cookie: dsh-auth-3080=•••; theme=dark",
            redactor.redactLine("Cookie: dsh-auth-3080=cookieSecretValue123; theme=dark"),
        )
        assertEquals(
            "Set-Cookie: dsh-auth-3080=•••; HttpOnly",
            redactor.redactLine("Set-Cookie: dsh-auth-3080=cookieSecretValue123; HttpOnly"),
        )
        assertEquals(
            "Cookie: dsh-auth-•••",
            redactor.redactLine("Cookie: dsh-auth-rawSessionId999"),
        )
        // Benign LLM token counters remain untouched.
        assertEquals(
            """{"prompt_tokens": 512, "completion_tokens": 128}""",
            redactor.redactLine("""{"prompt_tokens": 512, "completion_tokens": 128}"""),
        )
    }

    @Test
    fun tarExtractorRejectsHardlinkViaSymlinkEscapeAndAllowsSafeHardlink() {
        val extractRoot = File(tempDir, "rootfs-hl").apply { mkdirs() }
        val outsideFile = File(tempDir, "outside-secret.txt").apply { writeText("TOP_SECRET_DATA") }

        val tarBytes = buildTar(
            listOf(
                TarSpec.symlink("escape_link", outsideFile.absolutePath),
                TarSpec.hardlink("stolen.txt", "escape_link"),
                TarSpec.file("safe/orig.txt", "legitimate-payload".toByteArray()),
                TarSpec.hardlink("safe/copy.txt", "safe/orig.txt"),
            ),
        )

        TarExtractor(extractRoot).extractDecoded(ByteArrayInputStream(tarBytes))

        assertFalse(File(extractRoot, "stolen.txt").exists())
        assertEquals("legitimate-payload", File(extractRoot, "safe/orig.txt").readText())
        assertEquals("legitimate-payload", File(extractRoot, "safe/copy.txt").readText())
    }

    @Test
    fun tarExtractorSkipsDeferredDirChmodWhenReplacedBySymlink() {
        val extractRoot = File(tempDir, "rootfs-chmod").apply { mkdirs() }
        val outsideFile = File(tempDir, "outside-target.txt").apply { writeText("keep-perms") }
        val strictPerms = PosixFilePermissions.fromString("rw-------")
        Files.setPosixFilePermissions(outsideFile.toPath(), strictPerms)

        val tarBytes = buildTar(
            listOf(
                TarSpec.dir("victim", mode = 0x1FF), // 0777 queued in deferredDirModes
                TarSpec.symlink("victim", outsideFile.absolutePath),
            ),
        )

        TarExtractor(extractRoot).extractDecoded(ByteArrayInputStream(tarBytes))

        assertTrue(Files.isSymbolicLink(File(extractRoot, "victim").toPath()))
        assertEquals(strictPerms, Files.getPosixFilePermissions(outsideFile.toPath()))
    }

    @Test
    fun tarExtractorRejectsOversizedNegativeExtendedHeadersAndNulBytePaths() {
        // 1. Oversized GNU long name ('L') > 65536 bytes must throw IOException.
        val oversizedHeader = buildRawTarHeader(name = "././@LongLink", type = 'L', size = 70_000L)
        assertThrows(IOException::class.java) {
            TarExtractor(File(tempDir, "root-oversize").apply { mkdirs() })
                .extractDecoded(ByteArrayInputStream(oversizedHeader + ByteArray(1024)))
        }

        // 2. Zero-length GNU long name ('L') must throw IOException.
        val zeroLenHeader = buildRawTarHeader(name = "././@LongLink", type = 'L', size = 0L)
        assertThrows(IOException::class.java) {
            TarExtractor(File(tempDir, "root-zero").apply { mkdirs() })
                .extractDecoded(ByteArrayInputStream(zeroLenHeader + ByteArray(1024)))
        }

        // 3. Negative GNU base-256 size on 'L' must throw IOException.
        val negativeHeader = buildRawTarHeader(name = "././@LongLink", type = 'L', size = 0L).apply {
            for (i in 124 until 136) this[i] = 0xFF.toByte()
        }
        assertThrows(IOException::class.java) {
            TarExtractor(File(tempDir, "root-neg").apply { mkdirs() })
                .extractDecoded(ByteArrayInputStream(negativeHeader + ByteArray(1024)))
        }

        // 4. NUL byte in PAX path must be rejected while valid siblings extract cleanly.
        val nulRoot = File(tempDir, "root-nul").apply { mkdirs() }
        val nulTar = buildTar(
            listOf(
                TarSpec.pax(mapOf("path" to "evil\u0000injected.txt")),
                TarSpec.file("placeholder.txt", "bad".toByteArray()),
                TarSpec.file("clean/good.txt", "ok".toByteArray()),
            ),
        )
        TarExtractor(nulRoot).extractDecoded(ByteArrayInputStream(nulTar))
        assertFalse(File(nulRoot, "placeholder.txt").exists())
        assertEquals("ok", File(nulRoot, "clean/good.txt").readText())
    }

    @Test
    fun tarExtractorPrefixOnlyEvictionPreservesUnrelatedDirsWhileBlockingEscape() {
        val extractRoot = File(tempDir, "rootfs-prefix").apply { mkdirs() }
        val outsideDir = File(tempDir, "outside-prefix").apply { mkdirs() }

        val tarBytes = buildTar(
            listOf(
                TarSpec.dir("safe_dir"),
                TarSpec.file("safe_dir/first.txt", "one".toByteArray()),
                TarSpec.dir("victim_dir/nested"),
                TarSpec.file("victim_dir/nested/legit.txt", "two".toByteArray()),
                // Replace victim_dir with symlink outside root -> must evict victim_dir and victim_dir/nested.
                TarSpec.symlink("victim_dir", outsideDir.absolutePath),
                TarSpec.file("victim_dir/pwned.txt", "escape1".toByteArray()),
                TarSpec.file("victim_dir/nested/pwned2.txt", "escape2".toByteArray()),
                // Unrelated cached safe_dir continues extracting cleanly.
                TarSpec.file("safe_dir/second.txt", "three".toByteArray()),
            ),
        )

        TarExtractor(extractRoot).extractDecoded(ByteArrayInputStream(tarBytes))

        assertFalse(File(outsideDir, "pwned.txt").exists())
        assertFalse(File(outsideDir, "nested/pwned2.txt").exists())
        assertEquals("one", File(extractRoot, "safe_dir/first.txt").readText())
        assertEquals("three", File(extractRoot, "safe_dir/second.txt").readText())
    }

    @Test
    fun tarExtractorCanonicalizesDotSegmentsAndUsrMergeSymlinks() {
        val extractRoot = File(tempDir, "rootfs-canon").apply { mkdirs() }
        val outsideVictim = File(tempDir, "outside-victim.txt").apply { writeText("UNTOUCHED_SECRET") }
        val outsideMergeVictim = File(tempDir, "outside-merge-victim.txt").apply { writeText("UNTOUCHED_MERGE") }

        val tarBytes = buildTar(
            listOf(
                // 1. Symlink at sub/pwn -> outsideVictim, then overwrite via non-normalized `sub/./pwn`.
                // Canonical target path must hit writtenPaths and unlink the symlink instead of following it.
                TarSpec.dir("sub"),
                TarSpec.symlink("sub/pwn", outsideVictim.absolutePath),
                TarSpec.file("sub/./pwn", "safe-local-replacement".toByteArray()),
                // 2. Usr-merge layout: `bin` -> `usr/bin`.
                // Both symlink overwrite (`usr/bin/escape` -> outside, then `bin/escape` file) and
                // regular-file overwrite (`usr/bin/tool` then `bin/tool`) must canonicalize to `usr/bin/...`.
                TarSpec.dir("usr"),
                TarSpec.dir("usr/bin"),
                TarSpec.symlink("bin", "usr/bin"),
                TarSpec.symlink("usr/bin/escape", outsideMergeVictim.absolutePath),
                TarSpec.file("bin/escape", "safe-merged-file".toByteArray()),
                TarSpec.file("usr/bin/tool", "v1-original".toByteArray()),
                TarSpec.file("bin/tool", "v2-overwritten".toByteArray()),
                TarSpec.file("bin/./nested-dot.txt", "dot-via-merge".toByteArray()),
            ),
        )

        TarExtractor(extractRoot).extractDecoded(ByteArrayInputStream(tarBytes))

        // Outside targets must remain completely untouched.
        assertEquals("UNTOUCHED_SECRET", outsideVictim.readText())
        assertEquals("UNTOUCHED_MERGE", outsideMergeVictim.readText())

        // Symlinks must have been unlinked and replaced with regular local files.
        val localPwn = File(extractRoot, "sub/pwn")
        assertFalse(Files.isSymbolicLink(localPwn.toPath()))
        assertEquals("safe-local-replacement", localPwn.readText())

        val localMergeEscape = File(extractRoot, "usr/bin/escape")
        assertFalse(Files.isSymbolicLink(localMergeEscape.toPath()))
        assertEquals("safe-merged-file", localMergeEscape.readText())

        // Usr-merge writes must resolve deterministically into usr/bin/.
        assertEquals("v2-overwritten", File(extractRoot, "usr/bin/tool").readText())
        assertEquals("dot-via-merge", File(extractRoot, "usr/bin/nested-dot.txt").readText())
    }

    @Test
    fun benchmarkMultiBlockTarXzExtractionAndTenThousandLineRedaction() {
        // Build a multi-block .tar.xz with 200 small files + 1 larger (>256 KiB) file.
        val entries = ArrayList<TarSpec>(202)
        val expectedFiles = LinkedHashMap<String, ByteArray>()
        for (i in 0 until 200) {
            val path = "opt/dsh/node_modules/pkg_${i / 20}/file_$i.js"
            val data = patternBytes(1024 + (i % 7) * 512, seed = i + 1)
            entries += TarSpec.file(path, data)
            expectedFiles[path] = data
        }
        val largeData = patternBytes(300 * 1024, seed = 999)
        entries += TarSpec.file("opt/node/bin/blob.bin", largeData)
        expectedFiles["opt/node/bin/blob.bin"] = largeData

        val rawTar = buildTar(entries)
        val blockCount = 8
        val blockChunkSize = (rawTar.size + blockCount - 1) / blockCount
        val tarBlocks = (0 until rawTar.size step blockChunkSize).map { start ->
            rawTar.copyOfRange(start, minOf(start + blockChunkSize, rawTar.size))
        }
        val xzBytes = buildMultiBlockXz(tarBlocks)
        val xzFile = File(tempDir, "bench.tar.xz").apply { writeBytes(xzBytes) }
        val benchRoot = File(tempDir, "bench-rootfs").apply { mkdirs() }

        val extractStartNs = System.nanoTime()
        ParallelXZInputStream.openFile(xzFile, probeHeaders = false, workersCount = 4).use { decoded ->
            TarExtractor(benchRoot).extractDecoded(decoded)
        }
        val extractMs = (System.nanoTime() - extractStartNs) / 1_000_000L

        for ((rel, expected) in expectedFiles) {
            val actualFile = File(benchRoot, rel)
            assertTrue("Missing extracted file: $rel", actualFile.isFile)
            assertArrayEquals("Content mismatch for $rel", expected, actualFile.readBytes())
        }
        assertTrue("Multi-block .tar.xz extraction took too long: ${extractMs}ms", extractMs < 30_000L)

        // Benchmark 10,000-line redaction throughput (80% benign + 20% secret lines).
        val redactor = FeatherLogRedactor()
        val lines = Array(10_000) { idx ->
            when (idx % 10) {
                0 -> """{"event":"ready","token":"secretTokenVal$idx","port":3080}"""
                5 -> "Cookie: dsh-auth-3080=sessionSecret$idx; Bearer sk-proj1234567890abcdef"
                else -> "2026-12-06T21:00:00Z INFO worker-$idx completed request in 4ms status=ok"
            }
        }
        val redactStartNs = System.nanoTime()
        var secretHits = 0
        for (i in lines.indices) {
            val out = redactor.redactLine(lines[i])
            if (i % 10 == 0) {
                assertFalse(out.contains("secretTokenVal"))
                secretHits++
            } else if (i % 10 == 5) {
                assertFalse(out.contains("sessionSecret"))
                assertFalse(out.contains("sk-proj1234567890abcdef"))
                secretHits++
            } else {
                assertEquals(lines[i], out)
            }
        }
        val redactMs = (System.nanoTime() - redactStartNs) / 1_000_000L
        assertEquals(2_000, secretHits)
        assertTrue("10k-line redaction benchmark took too long: ${redactMs}ms", redactMs < 10_000L)
    }

    private fun patternBytes(size: Int, seed: Int): ByteArray = ByteArray(size) { i ->
        ((i * 31 + seed * 97) xor (i ushr 5)).toByte()
    }

    private fun concat(parts: List<ByteArray>): ByteArray {
        val out = ByteArrayOutputStream(parts.sumOf { it.size })
        for (p in parts) out.write(p)
        return out.toByteArray()
    }

    private fun buildMultiBlockXz(blocks: List<ByteArray>): ByteArray {
        val baos = ByteArrayOutputStream()
        XZOutputStream(baos, LZMA2Options(1)).use { xz ->
            for (block in blocks) {
                xz.write(block)
                xz.endBlock()
            }
        }
        return baos.toByteArray()
    }

    private class SeekableByteArrayInputStream(private val data: ByteArray) : SeekableInputStream() {
        private var pos: Long = 0L

        override fun length(): Long = data.size.toLong()

        override fun position(): Long = pos

        override fun seek(p: Long) {
            if (p < 0L) throw IOException("Negative seek position: $p")
            pos = p
        }

        override fun read(): Int =
            if (pos >= data.size) -1 else data[(pos++).toInt()].toInt() and 0xFF

        override fun read(buf: ByteArray, off: Int, len: Int): Int {
            if (len == 0) return 0
            if (pos >= data.size) return -1
            val count = minOf(len.toLong(), data.size.toLong() - pos).toInt()
            System.arraycopy(data, pos.toInt(), buf, off, count)
            pos += count
            return count
        }
    }

    private data class TarSpec(
        val name: String,
        val type: Char,
        val data: ByteArray = ByteArray(0),
        val linkTarget: String = "",
        val mode: Int = 0x1A4,
    ) {
        companion object {
            fun file(name: String, data: ByteArray) = TarSpec(name = name, type = '0', data = data, mode = 0x1A4)
            fun dir(name: String, mode: Int = 0x1ED) = TarSpec(name = name, type = '5', mode = mode)
            fun symlink(name: String, target: String) = TarSpec(name = name, type = '2', linkTarget = target, mode = 0x1FF)
            fun hardlink(name: String, target: String) = TarSpec(name = name, type = '1', linkTarget = target, mode = 0x1A4)
            fun pax(records: Map<String, String>) = TarSpec(name = "PaxHeader", type = 'x', data = encodePax(records), mode = 0x1A4)

            private fun encodePax(records: Map<String, String>): ByteArray {
                val out = ByteArrayOutputStream()
                for ((k, v) in records) {
                    val body = " $k=$v\n".toByteArray(Charsets.UTF_8)
                    var len = body.size + 1
                    while (len.toString().length + body.size != len) {
                        len = len.toString().length + body.size
                    }
                    out.write(len.toString().toByteArray(Charsets.US_ASCII))
                    out.write(body)
                }
                return out.toByteArray()
            }
        }
    }

    private fun buildRawTarHeader(name: String, type: Char, size: Long, mode: Int = 0x1A4): ByteArray {
        val header = ByteArray(512)
        writeAscii(header, 0, 100, name)
        writeAscii(header, 100, 8, "%07o\u0000".format(mode))
        writeAscii(header, 108, 8, "0000000\u0000")
        writeAscii(header, 116, 8, "0000000\u0000")
        writeAscii(header, 124, 12, "%011o\u0000".format(size))
        writeAscii(header, 136, 12, "00000000000\u0000")
        for (i in 148 until 156) header[i] = ' '.code.toByte()
        header[156] = type.code.toByte()
        writeAscii(header, 257, 6, "ustar\u0000")
        writeAscii(header, 263, 2, "00")
        var sum = 0
        for (b in header) sum += b.toInt() and 0xFF
        writeAscii(header, 148, 8, "%06o\u0000 ".format(sum))
        return header
    }

    private fun buildTar(entries: List<TarSpec>): ByteArray {
        val out = ByteArrayOutputStream()
        for (entry in entries) {
            val header = ByteArray(512)
            writeAscii(header, 0, 100, entry.name)
            writeAscii(header, 100, 8, "%07o\u0000".format(entry.mode))
            writeAscii(header, 108, 8, "0000000\u0000")
            writeAscii(header, 116, 8, "0000000\u0000")
            writeAscii(header, 124, 12, "%011o\u0000".format(entry.data.size))
            writeAscii(header, 136, 12, "00000000000\u0000")
            for (i in 148 until 156) header[i] = ' '.code.toByte()
            header[156] = entry.type.code.toByte()
            if (entry.linkTarget.isNotEmpty()) {
                writeAscii(header, 157, 100, entry.linkTarget)
            }
            writeAscii(header, 257, 6, "ustar\u0000")
            writeAscii(header, 263, 2, "00")
            var sum = 0
            for (b in header) sum += b.toInt() and 0xFF
            writeAscii(header, 148, 8, "%06o\u0000 ".format(sum))
            out.write(header)
            if (entry.data.isNotEmpty()) {
                out.write(entry.data)
                val rem = entry.data.size % 512
                if (rem != 0) out.write(ByteArray(512 - rem))
            }
        }
        // Two 512-byte zero blocks mark end-of-archive.
        out.write(ByteArray(1024))
        return out.toByteArray()
    }

    private fun writeAscii(dest: ByteArray, off: Int, maxLen: Int, text: String) {
        val bytes = text.toByteArray(Charsets.UTF_8)
        System.arraycopy(bytes, 0, dest, off, minOf(bytes.size, maxLen))
    }
}
