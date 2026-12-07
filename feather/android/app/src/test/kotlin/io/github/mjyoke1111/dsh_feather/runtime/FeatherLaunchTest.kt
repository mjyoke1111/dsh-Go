package io.github.mjyoke1111.dsh_feather.runtime

import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.file.Files
import java.nio.file.Paths
import java.security.InvalidKeyException
import java.util.Base64
import java.util.concurrent.atomic.AtomicInteger
import javax.crypto.KeyGenerator
import javax.crypto.spec.SecretKeySpec
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

class FeatherLaunchTest {

    private lateinit var tempDir: File

    @Before
    fun setUp() {
        tempDir = Files.createTempDirectory("feather-launch-test-").toFile()
        FeatherLaunch.clearPreparedDirectCache()
    }

    @After
    fun tearDown() {
        FeatherLaunch.clearPreparedDirectCache()
        FeatherRuntimeDownloader.deleteRecursivelySafely(tempDir)
    }

    @Test
    fun selectMethodFollowsDirectToTawcrootToProotFallbackMatrix() {
        val rootfs = createValidDirectRootfs(File(tempDir, "rootfs"))
        val nativeLibDir = File(tempDir, "libs").apply { mkdirs() }
        val tawcLib = File(nativeLibDir, FeatherLaunch.TAWCROOT_LIBRARY).apply { writeBytes(byteArrayOf(1, 2, 3)) }

        // Direct preferred when rootfs and ABI support it and .l2s is absent/empty.
        assertEquals(
            FeatherLaunch.LaunchMethod.DIRECT,
            FeatherLaunch.selectMethod(rootfs, "arm64-v8a", nativeLibDir.path, apiLevel = 34),
        )

        // Direct failed -> falls back to Tawcroot on API >= 29 when libtawcroot.so exists.
        assertEquals(
            FeatherLaunch.LaunchMethod.TAWCROOT,
            FeatherLaunch.selectMethod(rootfs, "arm64-v8a", nativeLibDir.path, apiLevel = 29, directFailed = true),
        )

        // API < 29 cannot use Tawcroot -> falls back to PRoot.
        assertEquals(
            FeatherLaunch.LaunchMethod.PROOT,
            FeatherLaunch.selectMethod(rootfs, "arm64-v8a", nativeLibDir.path, apiLevel = 28, directFailed = true),
        )

        // Both direct and tawcroot failed -> falls back to PRoot.
        assertEquals(
            FeatherLaunch.LaunchMethod.PROOT,
            FeatherLaunch.selectMethod(
                rootfs,
                "arm64-v8a",
                nativeLibDir.path,
                apiLevel = 34,
                directFailed = true,
                tawcFailed = true,
            ),
        )

        // Non-empty .l2s hardlink store disables Direct -> falls back to Tawcroot.
        val l2sDir = File(rootfs, "root/.l2s").apply { mkdirs() }
        val l2sEntry = File(l2sDir, "hardlink-obj").apply { writeText("data") }
        assertEquals(
            FeatherLaunch.LaunchMethod.TAWCROOT,
            FeatherLaunch.selectMethod(rootfs, "arm64-v8a", nativeLibDir.path, apiLevel = 34),
        )
        l2sEntry.delete()

        // Unsupported ABI disables Direct -> falls back to Tawcroot (or PRoot without libtawcroot.so).
        assertEquals(
            FeatherLaunch.LaunchMethod.TAWCROOT,
            FeatherLaunch.selectMethod(rootfs, "armeabi-v7a", nativeLibDir.path, apiLevel = 34),
        )
        tawcLib.delete()
        assertEquals(
            FeatherLaunch.LaunchMethod.PROOT,
            FeatherLaunch.selectMethod(rootfs, "armeabi-v7a", nativeLibDir.path, apiLevel = 34),
        )

        // Missing direct preload script disables Direct.
        File(rootfs, FeatherLaunch.DIRECT_PRELOAD).delete()
        assertEquals(
            FeatherLaunch.LaunchMethod.PROOT,
            FeatherLaunch.selectMethod(rootfs, "arm64-v8a", nativeLibDir.path, apiLevel = 34),
        )
    }

    @Test
    fun webArgumentsAcceptsValidCommandsAndRejectsInjectionOrUnsafeFlags() {
        val valid = "echo \$\$ > /tmp/dsh-web.pid; exec /usr/local/bin/dsh web " +
            "--patch /etc/dsh-app/dsh-web.patch.yml --host 127.0.0.1 --port 3080 --no-open"
        assertEquals(
            listOf("web", "--patch", "/etc/dsh-app/dsh-web.patch.yml", "--host", "127.0.0.1", "--port", "3080", "--no-open"),
            FeatherLaunch.webArguments(valid),
        )

        val invalidCommands = listOf(
            // Shell injection payloads
            "echo \$\$ > /tmp/dsh-web.pid; exec /usr/local/bin/dsh web --host 127.0.0.1 --port 3080; id",
            "echo \$\$ > /tmp/dsh-web.pid; exec /usr/local/bin/dsh web --host 127.0.0.1 --port \$(id)",
            "echo \$\$ > /tmp/dsh-web.pid; exec /usr/local/bin/dsh web --host 127.0.0.1 --port `id`",
            "echo \$\$ > /tmp/dsh-web.pid; exec /usr/local/bin/dsh web --host 127.0.0.1 --port 3080 | cat",
            "echo \$\$ > /tmp/dsh-web.pid; exec /usr/local/bin/dsh web --host 127.0.0.1 --port 3080\nwhoami",
            // Non-loopback host
            "echo \$\$ > /tmp/dsh-web.pid; exec /usr/local/bin/dsh web --host 0.0.0.0 --port 3080 --no-open",
            // Out-of-range port
            "echo \$\$ > /tmp/dsh-web.pid; exec /usr/local/bin/dsh web --host 127.0.0.1 --port 70000",
            // Relative patch path
            "echo \$\$ > /tmp/dsh-web.pid; exec /usr/local/bin/dsh web --patch relative.yml --host 127.0.0.1 --port 3080",
            // Wrong subcommand
            "echo \$\$ > /tmp/dsh-web.pid; exec /usr/local/bin/dsh run --host 127.0.0.1 --port 3080",
            // Unknown flag
            "echo \$\$ > /tmp/dsh-web.pid; exec /usr/local/bin/dsh web --eval bad --host 127.0.0.1 --port 3080",
            // Missing required port
            "echo \$\$ > /tmp/dsh-web.pid; exec /usr/local/bin/dsh web --host 127.0.0.1 --no-open",
            // Wrong prefix
            "/usr/local/bin/dsh web --host 127.0.0.1 --port 3080",
        )
        for (cmd in invalidCommands) {
            assertThrows("Expected rejection for: $cmd", IllegalArgumentException::class.java) {
                FeatherLaunch.webArguments(cmd)
            }
        }
    }

    @Test
    fun elfHasInterpreterDetectsDynamicVsStaticAndRejectsInvalidElfs() {
        val dynamicElf = File(tempDir, "dynamic.elf").apply {
            writeBytes(buildMinimalElf64(programHeaderTypes = listOf(1, 3))) // PT_LOAD + PT_INTERP
        }
        val staticElf = File(tempDir, "static.elf").apply {
            writeBytes(buildMinimalElf64(programHeaderTypes = listOf(1, 2))) // PT_LOAD + PT_DYNAMIC (no PT_INTERP)
        }
        val notElf = File(tempDir, "not.elf").apply {
            writeBytes(ByteArray(128) { 0x41 })
        }
        val elf32 = File(tempDir, "elf32.elf").apply {
            val bytes = buildMinimalElf64(programHeaderTypes = listOf(3))
            bytes[4] = 1 // ELFCLASS32
            writeBytes(bytes)
        }

        assertTrue(FeatherLaunch.elfHasInterpreter(dynamicElf))
        assertFalse(FeatherLaunch.elfHasInterpreter(staticElf))
        assertThrows(IllegalArgumentException::class.java) { FeatherLaunch.elfHasInterpreter(notElf) }
        assertThrows(IllegalArgumentException::class.java) { FeatherLaunch.elfHasInterpreter(elf32) }
    }

    @Test
    fun prepareDirectCachesFingerprintAndInvalidatesOnVersionOrLibDirChange() {
        val rootfs = createValidDirectRootfs(File(tempDir, "rootfs-cache"))
        val nativeLibDir = "/data/app/libs-v1"
        val argv = sampleDirectProotArgv(rootfs, nativeLibDir, port = 3080)
        val hostEnv = mapOf(
            "LD_LIBRARY_PATH" to nativeLibDir,
            "PROOT_LOADER" to "$nativeLibDir/libproot-loader.so",
            "PROOT_TMP_DIR" to File(tempDir, "tmp").path,
            "PROOT_L2S_DIR" to "${rootfs.canonicalPath}/root/.l2s",
        )

        val plan1 = FeatherLaunch.prepareDirect(
            rootfs = rootfs,
            abi = "arm64-v8a",
            argv = argv,
            hostEnv = hostEnv,
            port = 3080,
            runtimeVersion = "r15-v1",
            nativeLibraryDir = nativeLibDir,
        )
        assertEquals(FeatherLaunch.LaunchMethod.DIRECT, plan1.method)
        assertEquals("1", plan1.environment["DSH_GO_DIRECT_MAIN"])
        assertTrue(File(rootfs, "opt/dsh-app/direct/config.json").isFile)
        assertTrue(File(rootfs, "opt/dsh-app/direct/bin/node").canExecute())

        // Corrupt ripgrep binary to non-ELF: a warm cache hit with the same (runtimeVersion, rootPath, nativeLibraryDir)
        // must skip ELF header parsing and wrapper file checks completely.
        val rgFile = File(rootfs, "opt/dsh/node_modules/@vscode/ripgrep-linux-arm64/bin/rg")
        rgFile.writeBytes(ByteArray(128) { 0x00 })

        val plan2 = FeatherLaunch.prepareDirect(
            rootfs = rootfs,
            abi = "arm64-v8a",
            argv = argv,
            hostEnv = hostEnv,
            port = 3080,
            runtimeVersion = "r15-v1",
            nativeLibraryDir = nativeLibDir,
        )
        assertEquals(plan1.argv, plan2.argv)

        // Changing runtimeVersion must invalidate the cache, re-read ELF header, and detect corrupted rg.
        assertThrows(IllegalArgumentException::class.java) {
            FeatherLaunch.prepareDirect(
                rootfs = rootfs,
                abi = "arm64-v8a",
                argv = argv,
                hostEnv = hostEnv,
                port = 3080,
                runtimeVersion = "r16-v2",
                nativeLibraryDir = nativeLibDir,
            )
        }

        // Changing nativeLibraryDir must also miss cache.
        assertThrows(IllegalArgumentException::class.java) {
            FeatherLaunch.prepareDirect(
                rootfs = rootfs,
                abi = "arm64-v8a",
                argv = argv,
                hostEnv = hostEnv,
                port = 3080,
                runtimeVersion = "r15-v1",
                nativeLibraryDir = "/data/app/libs-v2",
            )
        }

        // Cold restart simulation: clearing in-memory cache still hits persisted `.prepared.v1` disk fingerprint
        // and skips re-reading the corrupted ripgrep ELF binary.
        val fpFile = File(rootfs, "opt/dsh-app/direct/${FeatherLaunch.PREPARED_FINGERPRINT_FILE}")
        assertTrue("Expected .prepared.v1 disk fingerprint file", fpFile.isFile)
        FeatherLaunch.clearPreparedDirectCache()
        val plan3 = FeatherLaunch.prepareDirect(
            rootfs = rootfs,
            abi = "arm64-v8a",
            argv = argv,
            hostEnv = hostEnv,
            port = 3080,
            runtimeVersion = "r15-v1",
            nativeLibraryDir = nativeLibDir,
        )
        assertEquals(plan1.argv, plan3.argv)

        // Explicit rootfs cache invalidation removes `.prepared.v1` and forces full regeneration.
        FeatherLaunch.clearPreparedDirectCache(rootfs)
        assertFalse(fpFile.exists())
        assertThrows(IllegalArgumentException::class.java) {
            FeatherLaunch.prepareDirect(
                rootfs = rootfs,
                abi = "arm64-v8a",
                argv = argv,
                hostEnv = hostEnv,
                port = 3080,
                runtimeVersion = "r15-v1",
                nativeLibraryDir = nativeLibDir,
            )
        }
    }

    @Test
    fun untangleTawcrootLinksRestoresRealFilesAndRejectsUnsafeTokens() {
        val runtimeBase = File(tempDir, "runtime").apply { mkdirs() }
        val rootfs = File(runtimeBase, "rootfs").apply { mkdirs() }
        val store = File(runtimeBase, "tawcroot").apply { mkdirs() }
        val objects = File(store, "link").apply { mkdirs() }

        // Valid emulated hardlink pointing to object "42" + stale tawc temp file.
        val objFile = File(objects, "42").apply { writeText("hardlink-payload") }
        val linkDir = File(rootfs, "data/ws").apply { mkdirs() }
        val linkPath = File(linkDir, "restored.txt").toPath()
        Files.createSymbolicLink(linkPath, Paths.get("tawcroot:link:42"))
        val staleTemp = File(linkDir, ".dsh-feather-tawc-0123456789abcdef.tmp").apply { writeText("stale") }

        assertTrue(FeatherLaunch.tawcrootLinksPending(rootfs))
        FeatherLaunch.untangleTawcrootLinks(rootfs)

        assertFalse(Files.isSymbolicLink(linkPath))
        assertTrue(Files.isRegularFile(linkPath))
        assertEquals("hardlink-payload", linkPath.toFile().readText())
        assertFalse(staleTemp.exists())
        assertFalse(store.exists())
        assertFalse(objFile.exists())

        // Unsafe traversal token ("tawcroot:link:../secret") must NOT be resolved and store must remain intact.
        val secretFile = File(store, "secret").apply {
            parentFile?.mkdirs()
            writeText("do-not-copy")
        }
        objects.mkdirs()
        File(objects, "keep").writeText("keep")
        val badLink = File(linkDir, "escape.txt").toPath()
        Files.createSymbolicLink(badLink, Paths.get("tawcroot:link:../secret"))

        FeatherLaunch.untangleTawcrootLinks(rootfs)

        assertTrue(Files.isSymbolicLink(badLink))
        assertTrue(store.exists())
        assertTrue(secretFile.exists())
    }

    @Test
    fun secureStoreEngineEncryptsDecryptsAndFailsClosedOnKeystoreErrors() {
        val key = KeyGenerator.getInstance("AES").apply { init(256) }.generateKey()
        val engine = FeatherSecureStore.Engine { key }

        val secret = listOf("sk", "deepseek", "secret", "token", "1234567890").joinToString("-")
        val enc1 = engine.encrypt(secret)
        val enc2 = engine.encrypt(secret)

        assertTrue(enc1.startsWith(FeatherSecureStore.PREFIX))
        assertNotEquals(enc1, enc2) // Fresh 12-byte random IV per encryption
        assertEquals(secret, engine.decrypt(enc1))
        assertEquals(secret, engine.decrypt(enc2))

        // Literal plaintext beginning with the enc:v1: prefix MUST still be encrypted and round-trip cleanly.
        val literalPrefixed = "${FeatherSecureStore.PREFIX}literal-user-secret"
        val encPrefixed = engine.encrypt(literalPrefixed)
        assertNotEquals(literalPrefixed, encPrefixed)
        assertTrue(encPrefixed.startsWith(FeatherSecureStore.PREFIX))
        assertEquals(literalPrefixed, engine.decrypt(encPrefixed))

        // Legacy plaintext passthrough & empty string.
        assertEquals("legacy-plaintext", engine.decrypt("legacy-plaintext"))
        assertEquals("", engine.encrypt(""))

        // Tampered ciphertext must fail GCM authentication cleanly without throwing.
        val raw = Base64.getDecoder().decode(enc1.removePrefix(FeatherSecureStore.PREFIX))
        raw[raw.lastIndex] = (raw[raw.lastIndex].toInt() xor 0xFF).toByte()
        val tampered = FeatherSecureStore.PREFIX + Base64.getEncoder().encodeToString(raw)
        assertNull(engine.decrypt(tampered))

        // Invalid base64 and short payloads must also fail closed to null.
        assertNull(engine.decrypt("${FeatherSecureStore.PREFIX}!!!not-base64!!!"))
        assertNull(engine.decrypt(FeatherSecureStore.PREFIX + Base64.getEncoder().encodeToString(ByteArray(10))))

        // Keystore failure must throw KeystoreException (never silently downgrade to plaintext!).
        val broken = FeatherSecureStore.Engine { error("keystore unavailable") }
        assertThrows(FeatherSecureStore.KeystoreException::class.java) {
            broken.encrypt(secret)
        }
        assertThrows(FeatherSecureStore.KeystoreException::class.java) {
            broken.decrypt(enc1)
        }

        // Key caching: keyProvider is invoked only once across repeated encrypt/decrypt calls.
        val cachedCalls = AtomicInteger(0)
        val cachedEngine = FeatherSecureStore.Engine {
            cachedCalls.incrementAndGet()
            key
        }
        repeat(5) {
            val c = cachedEngine.encrypt(secret)
            assertEquals(secret, cachedEngine.decrypt(c))
        }
        assertEquals("SecretKey must be cached across encrypt/decrypt calls", 1, cachedCalls.get())

        // InvalidKeyException triggers automatic cache eviction + 1 transparent reload retry.
        val retryCalls = AtomicInteger(0)
        val badAesKey = SecretKeySpec(byteArrayOf(0x01), "AES") // 1-byte AES key -> InvalidKeyException in Cipher.init
        val retryEngine = FeatherSecureStore.Engine {
            if (retryCalls.incrementAndGet() == 1) badAesKey else key
        }
        val retriedCipher = retryEngine.encrypt(secret)
        assertEquals("Expected 1 reload retry after InvalidKeyException", 2, retryCalls.get())
        assertEquals(secret, retryEngine.decrypt(retriedCipher))
        assertEquals("Reloaded key must remain cached for subsequent decrypt", 2, retryCalls.get())

        // Persistent InvalidKeyException fails closed after at most 1 retry (no infinite loop).
        val alwaysInvalidCalls = AtomicInteger(0)
        val alwaysInvalidEngine = FeatherSecureStore.Engine {
            alwaysInvalidCalls.incrementAndGet()
            badAesKey
        }
        val err = assertThrows(FeatherSecureStore.KeystoreException::class.java) {
            alwaysInvalidEngine.encrypt(secret)
        }
        assertTrue(err.cause is InvalidKeyException)
        assertEquals(2, alwaysInvalidCalls.get())
    }

    private fun createValidDirectRootfs(rootfs: File): File {
        rootfs.mkdirs()
        for (rel in listOf(
            FeatherLaunch.DIRECT_PRELOAD,
            "opt/dsh-go/direct/dns.mjs",
            "opt/dsh-go/direct/modules.mjs",
            "opt/dsh-go/direct/native-addons.json",
        )) {
            File(rootfs, rel).apply {
                parentFile?.mkdirs()
                writeText("// stub\n")
            }
        }
        for (execRel in listOf(
            FeatherLaunch.loaderPath("arm64-v8a"),
            "opt/node/bin/node",
        )) {
            File(rootfs, execRel).apply {
                parentFile?.mkdirs()
                writeBytes(byteArrayOf(0x7f, 69, 76, 70))
                setExecutable(true, true)
            }
        }
        File(rootfs, "opt/dsh/node_modules/@vscode/ripgrep-linux-arm64/bin/rg").apply {
            parentFile?.mkdirs()
            writeBytes(buildMinimalElf64(programHeaderTypes = listOf(1, 3)))
            setExecutable(true, true)
        }
        File(rootfs, "root").mkdirs()
        File(rootfs, "tmp").mkdirs()
        return rootfs
    }

    private fun sampleDirectProotArgv(rootfs: File, nativeLibDir: String, port: Int): List<String> {
        val rootPath = rootfs.canonicalPath
        return listOf(
            "$nativeLibDir/libproot.so",
            "--rootfs=$rootPath",
            "--cwd=/root",
            "-b", "/dev",
            "-b", "/proc",
            "/usr/bin/env",
            "-i",
            "HOME=/root",
            "PATH=/usr/local/bin:/usr/bin:/bin",
            "TMPDIR=/tmp",
            "/bin/sh",
            "-c",
            "echo \$\$ > /tmp/dsh-web.pid; exec /usr/local/bin/dsh web --host 127.0.0.1 --port $port --no-open",
        )
    }

    private fun buildMinimalElf64(programHeaderTypes: List<Int>): ByteArray {
        val phoff = 64
        val phentsize = 56
        val totalSize = phoff + phentsize * programHeaderTypes.size
        val buf = ByteBuffer.allocate(totalSize).order(ByteOrder.LITTLE_ENDIAN)
        buf.put(0, 0x7f.toByte())
        buf.put(1, 'E'.code.toByte())
        buf.put(2, 'L'.code.toByte())
        buf.put(3, 'F'.code.toByte())
        buf.put(4, 2.toByte()) // ELFCLASS64
        buf.put(5, 1.toByte()) // ELFDATA2LSB
        buf.putLong(32, phoff.toLong())
        buf.putShort(54, phentsize.toShort())
        buf.putShort(56, programHeaderTypes.size.toShort())
        for ((idx, pType) in programHeaderTypes.withIndex()) {
            buf.putInt(phoff + idx * phentsize, pType)
        }
        return buf.array()
    }
}
