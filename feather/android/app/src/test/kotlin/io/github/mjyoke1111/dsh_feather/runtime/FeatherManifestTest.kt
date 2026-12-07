package io.github.mjyoke1111.dsh_feather.runtime

import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class FeatherManifestTest {

    private val r15ManifestJson = """
        {
          "schema": 1,
          "runtimeVersion": "r15-dsh0.2.2-rc.1-node24.22.1-ubuntu24.04.5-6c3ae176638c",
          "abi": "arm64-v8a",
          "rootfs": "rootfs-arm64-v8a.tar.xz",
          "rootfsFormat": "tar.xz",
          "rootfsSha256": "7469551c7c19f0c8d16dc4c558762fca09fc95f1d2d99db8cd8d7367a4ba9082",
          "rootfsBytes": 155648540,
          "uncompressedBytes": 620000000,
          "dshVersion": "0.2.2-rc.1",
          "nodeVersion": "24.22.1",
          "launch": {
            "argv": [
              "{NATIVE_LIB_DIR}/libproot.so",
              "--rootfs={ROOTFS}",
              "/usr/bin/env",
              "-i",
              "HOME=/root",
              "NODE_OPTIONS=--dns-result-order=ipv4first",
              "{GUEST_ENV}",
              "/bin/sh",
              "-c",
              "echo ${'$'}${'$'} > /tmp/dsh-web.pid; exec /usr/local/bin/dsh web --host 127.0.0.1 --port {PORT} --no-open"
            ],
            "env": {
              "PROOT_LOADER": "{NATIVE_LIB_DIR}/libproot-loader.so",
              "PROOT_TMP_DIR": "{TMP}",
              "LD_LIBRARY_PATH": "{NATIVE_LIB_DIR}"
            }
          }
        }
    """.trimIndent()

    @Test
    fun parsesSchema1ReleaseR15Manifest() {
        val manifest = FeatherManifest.parse(r15ManifestJson)
        assertEquals(1, manifest.schema)
        assertEquals("r15-dsh0.2.2-rc.1-node24.22.1-ubuntu24.04.5-6c3ae176638c", manifest.runtimeVersion)
        assertEquals("arm64-v8a", manifest.abi)
        assertEquals("0.2.2-rc.1", manifest.dshVersion)
        assertEquals("24.22.1", manifest.nodeVersion)
        assertEquals("rootfs-arm64-v8a.tar.xz", manifest.rootfsAsset)
        assertEquals(155648540L, manifest.rootfsBytes)
        assertEquals(620000000L, manifest.uncompressedBytes)
        assertEquals(
            "7469551c7c19f0c8d16dc4c558762fca09fc95f1d2d99db8cd8d7367a4ba9082",
            manifest.rootfsSha256,
        )
        assertEquals(1, manifest.archives.size)
        assertFalse(manifest.isZstd)
        assertFalse(manifest.primaryArchive.isZstd)
        assertTrue(manifest.primaryArchive.isXz)
        assertFalse(manifest.primaryArchive.isGzip)
        assertEquals(10, manifest.launchArgv.size)
        assertEquals("{NATIVE_LIB_DIR}/libproot-loader.so", manifest.launchEnv["PROOT_LOADER"])
    }

    @Test
    fun parsesSchema1ZstdManifestAndExposesIsZstd() {
        val sha = "dcf4b109449b1caa3261fc958cc04359bc6ac42fb679b33155a68463eb18fe9e"
        val zstJson = """
            {
              "schema": 1,
              "runtimeVersion": "r16-dsh0.2.2-rc.1-node24.22.1-ubuntu24.04.5-dcf4b109449b",
              "abi": "arm64-v8a",
              "rootfs": "rootfs-arm64-v8a.tar.zst",
              "rootfsFormat": "tar.zst",
              "rootfsSha256": "$sha",
              "rootfsBytes": 172733699,
              "uncompressedBytes": 781667414,
              "dshVersion": "0.2.2-rc.1",
              "nodeVersion": "24.22.1",
              "launch": { "argv": [], "env": {} }
            }
        """.trimIndent()

        val manifest = FeatherManifest.parse(zstJson)
        assertEquals(1, manifest.schema)
        assertEquals("r16-dsh0.2.2-rc.1-node24.22.1-ubuntu24.04.5-dcf4b109449b", manifest.runtimeVersion)
        assertEquals("rootfs-arm64-v8a.tar.zst", manifest.rootfsAsset)
        assertTrue(manifest.isZstd)
        assertTrue(manifest.primaryArchive.isZstd)
        assertFalse(manifest.primaryArchive.isXz)
        assertFalse(manifest.primaryArchive.isGzip)
        assertEquals(sha, manifest.rootfsSha256)
        assertEquals(172733699L, manifest.rootfsBytes)
        assertEquals(172733699L, manifest.totalBytes)
        assertEquals(781667414L, manifest.uncompressedBytes)
        assertFalse(manifest.isLayered)
        assertNull(manifest.baseArchive)
        assertNull(manifest.engineArchive)
        assertNull(manifest.primaryArchive.role)
    }

    @Test
    fun parsesSchema2LayeredZstdManifest() {
        val baseSha = "d".repeat(64)
        val engineSha = "c".repeat(64)
        val tarSha = "e".repeat(64)
        val json = """
            {
              "schema": 2,
              "runtimeVersion": "r17-layered-zstd",
              "abi": "arm64-v8a",
              "dshVersion": "0.2.2-rc.1",
              "nodeVersion": "24.22.1",
              "layers": {
                "base": {
                  "asset": "base-arm64-v8a.tar.zst",
                  "bytes": 110000000,
                  "tarBytes": 400000000,
                  "uncompressedBytes": 420000000,
                  "sha256": "$baseSha",
                  "tarSha256": "$tarSha"
                },
                "engine": {
                  "asset": "engine-arm64-v8a.tar.zst",
                  "bytes": 55000000,
                  "tarBytes": 180000000,
                  "uncompressedBytes": 190000000,
                  "sha256": "$engineSha",
                  "tarSha256": "$tarSha"
                }
              },
              "launch": { "argv": [], "env": {} }
            }
        """.trimIndent()

        val manifest = FeatherManifest.parse(json)
        assertEquals(2, manifest.schema)
        assertEquals(2, manifest.archives.size)
        assertTrue(manifest.isZstd)
        assertTrue(manifest.isLayered)
        assertTrue(manifest.archives[0].isZstd)
        assertTrue(manifest.archives[1].isZstd)
        assertEquals("base", manifest.archives[0].role)
        assertEquals("engine", manifest.archives[1].role)
        assertEquals("base-arm64-v8a.tar.zst", manifest.archives[0].asset)
        assertEquals("engine-arm64-v8a.tar.zst", manifest.archives[1].asset)
        assertNotNull(manifest.baseArchive)
        assertNotNull(manifest.engineArchive)
        assertEquals(baseSha, manifest.baseArchive!!.sha256)
        assertEquals(engineSha, manifest.engineArchive!!.sha256)
        assertEquals(165000000L, manifest.rootfsBytes)
        assertEquals(165000000L, manifest.totalBytes)
        assertNull(manifest.rootfsSha256)
    }

    @Test
    fun parsesSchema2ArchivesArrayManifest() {
        val baseSha = "1".repeat(64)
        val engineSha = "2".repeat(64)
        val json = """
            {
              "schema": 2,
              "runtimeVersion": "r17-dsh0.2.2-rc.1-node24.22.1-ubuntu24.04.5-111111111111",
              "abi": "arm64-v8a",
              "dshVersion": "0.2.2-rc.1",
              "nodeVersion": "24.22.1",
              "rootfsFormat": "tar.zst",
              "archives": [
                {
                  "role": "base",
                  "asset": "base-arm64-v8a.tar.zst",
                  "bytes": 112000000,
                  "sha256": "${baseSha.uppercase()}",
                  "uncompressedBytes": 410000000
                },
                {
                  "role": "engine",
                  "asset": "engine-arm64-v8a.tar.zst",
                  "bytes": 38000000,
                  "sha256": "$engineSha",
                  "uncompressedBytes": 165000000
                }
              ],
              "launch": { "argv": ["/bin/sh"], "env": { "HOME": "/root" } }
            }
        """.trimIndent()

        val manifest = FeatherManifest.parse(json)
        assertEquals(2, manifest.schema)
        assertTrue(manifest.isLayered)
        assertTrue(manifest.isZstd)
        assertEquals(2, manifest.archives.size)
        assertEquals("base", manifest.baseArchive?.role)
        assertEquals("base-arm64-v8a.tar.zst", manifest.baseArchive?.asset)
        assertEquals(baseSha, manifest.baseArchive?.sha256)
        assertEquals("engine", manifest.engineArchive?.role)
        assertEquals("engine-arm64-v8a.tar.zst", manifest.engineArchive?.asset)
        assertEquals(engineSha, manifest.engineArchive?.sha256)
        assertEquals(150000000L, manifest.totalBytes)
        assertEquals(150000000L, manifest.rootfsBytes)
        assertEquals(575000000L, manifest.uncompressedBytes)
        assertEquals(listOf("/bin/sh"), manifest.launchArgv)
        assertEquals("/root", manifest.launchEnv["HOME"])
    }

    @Test
    fun pinnedR17Schema2ConstantsAndManifestContractAreConsistent() {
        assertEquals("runtime-arm64-v8a-r17", FeatherRuntimeDownloader.RELEASE_TAG)
        assertEquals(
            FeatherRuntimeDownloader.BASE_SIZE_BYTES + FeatherRuntimeDownloader.ENGINE_SIZE_BYTES,
            FeatherRuntimeDownloader.ROOTFS_SIZE_BYTES,
        )
        assertTrue(FeatherRuntimeDownloader.ROOTFS_URL.endsWith("/base-arm64-v8a.tar.zst"))
        assertTrue(FeatherRuntimeDownloader.ENGINE_URL.endsWith("/engine-arm64-v8a.tar.zst"))

        val r17Json = """
            {
              "schema": 2,
              "runtimeVersion": "${FeatherRuntimeDownloader.RUNTIME_VERSION}",
              "abi": "arm64-v8a",
              "dshVersion": "${FeatherRuntimeDownloader.DSH_VERSION}",
              "nodeVersion": "${FeatherRuntimeDownloader.NODE_VERSION}",
              "layers": {
                "base": {
                  "asset": "base-arm64-v8a.tar.zst",
                  "bytes": ${FeatherRuntimeDownloader.BASE_SIZE_BYTES},
                  "tarBytes": 411340800,
                  "uncompressedBytes": 401723651,
                  "sha256": "${FeatherRuntimeDownloader.ROOTFS_SHA256}",
                  "tarSha256": "3473bd16a73ad0e202a68ac0c842049e898c1d24a9de54c77f768df7cba0f7ec"
                },
                "engine": {
                  "asset": "engine-arm64-v8a.tar.zst",
                  "bytes": ${FeatherRuntimeDownloader.ENGINE_SIZE_BYTES},
                  "tarBytes": 377866240,
                  "uncompressedBytes": 363953541,
                  "sha256": "${FeatherRuntimeDownloader.ENGINE_SHA256}",
                  "tarSha256": "471fe4e18c6a6f7cbb7089955d8b0f553057f147a46784d4c2cbe0606c04b9f5"
                }
              },
              "launch": { "argv": [], "env": {} }
            }
        """.trimIndent()

        val manifest = FeatherManifest.parse(r17Json)
        assertEquals(2, manifest.schema)
        assertTrue(manifest.isLayered)
        assertTrue(manifest.isZstd)
        assertEquals(FeatherRuntimeDownloader.RUNTIME_VERSION, manifest.runtimeVersion)
        assertEquals(FeatherRuntimeDownloader.ROOTFS_SIZE_BYTES, manifest.totalBytes)
        assertEquals(FeatherRuntimeDownloader.BASE_SIZE_BYTES, manifest.baseArchive?.bytes)
        assertEquals(FeatherRuntimeDownloader.ROOTFS_SHA256, manifest.baseArchive?.sha256)
        assertEquals(FeatherRuntimeDownloader.ENGINE_SIZE_BYTES, manifest.engineArchive?.bytes)
        assertEquals(FeatherRuntimeDownloader.ENGINE_SHA256, manifest.engineArchive?.sha256)
    }

    @Test
    fun loadsManifestFromDiskFile() {
        val temp = Files.createTempFile("feather-manifest-", ".json").toFile()
        try {
            temp.writeText(r15ManifestJson, Charsets.UTF_8)
            val manifest = FeatherManifest.load(temp)
            assertEquals("0.2.2-rc.1", manifest.dshVersion)
            assertEquals("rootfs-arm64-v8a.tar.xz", manifest.rootfsAsset)
        } finally {
            temp.delete()
        }
    }

    @Test
    fun parsesSchema2LayeredManifest() {
        val sha = "a".repeat(64)
        val tarSha = "b".repeat(64)
        val json = """
            {
              "schema": 2,
              "runtimeVersion": "r16-layered",
              "abi": "arm64-v8a",
              "dshVersion": "0.2.2-rc.1",
              "nodeVersion": "24.22.1",
              "layers": {
                "base": {
                  "asset": "base-arm64-v8a.tar.xz",
                  "bytes": 100000000,
                  "tarBytes": 400000000,
                  "uncompressedBytes": 420000000,
                  "sha256": "$sha",
                  "tarSha256": "$tarSha"
                },
                "engine": {
                  "asset": "engine-arm64-v8a.tar.xz",
                  "bytes": 50000000,
                  "tarBytes": 180000000,
                  "uncompressedBytes": 190000000,
                  "sha256": "$sha",
                  "tarSha256": "$tarSha"
                }
              },
              "launch": { "argv": [], "env": {} }
            }
        """.trimIndent()

        val manifest = FeatherManifest.parse(json)
        assertEquals(2, manifest.schema)
        assertEquals(2, manifest.archives.size)
        assertEquals("base-arm64-v8a.tar.xz", manifest.archives[0].asset)
        assertEquals("engine-arm64-v8a.tar.xz", manifest.archives[1].asset)
        assertEquals(150000000L, manifest.rootfsBytes)
        assertEquals(610000000L, manifest.uncompressedBytes)
    }

    @Test
    fun rejectsMalformedOrInvalidManifests() {
        assertThrows(IllegalArgumentException::class.java) {
            FeatherManifest.parse("not json")
        }
        assertThrows(IllegalArgumentException::class.java) {
            FeatherManifest.parse("""{"schema":1,"rootfs":"rootfs-arm64-v8a.tar.xz"}""")
        }
        assertThrows(IllegalArgumentException::class.java) {
            FeatherManifest.parse("""{"schema":1,"runtimeVersion":"r15"}""")
        }
        assertThrows(IllegalArgumentException::class.java) {
            FeatherManifest.parse(
                """{"schema":1,"runtimeVersion":"r15","rootfs":"rootfs.tar.xz","rootfsSha256":"short"}""",
            )
        }
        assertThrows(IllegalArgumentException::class.java) {
            FeatherManifest.parse(
                """{"schema":99,"runtimeVersion":"r15","rootfs":"rootfs.tar.xz"}""",
            )
        }
        assertThrows(IllegalArgumentException::class.java) {
            FeatherManifest.parse(
                """{"schema":1,"runtimeVersion":"r15","rootfs":"rootfs.tar.xz","layers":{}}""",
            )
        }
        assertThrows(IllegalArgumentException::class.java) {
            FeatherManifest.parse(
                """{"schema":2,"runtimeVersion":"r15","abi":"arm64-v8a","rootfs":"rootfs.tar.xz","layers":{}}""",
            )
        }
        assertThrows(IllegalArgumentException::class.java) {
            FeatherManifest.parse(
                """{"schema":1,"runtimeVersion":"r16","rootfs":"rootfs-arm64-v8a.tar.bz2"}""",
            )
        }
        assertThrows(IllegalArgumentException::class.java) {
            FeatherManifest.parse(
                """{"schema":1,"runtimeVersion":"r16","rootfs":"rootfs-arm64-v8a.tar.zst","rootfsFormat":"tar.bz2"}""",
            )
        }
        assertThrows(IllegalArgumentException::class.java) {
            FeatherManifest.parse(
                """{"schema":1,"runtimeVersion":"r16","rootfs":"../rootfs-arm64-v8a.tar.zst"}""",
            )
        }
        assertThrows(IllegalArgumentException::class.java) {
            FeatherManifest.parse(
                """{"schema":1,"runtimeVersion":"r16","rootfs":"sub/rootfs-arm64-v8a.tar.zst"}""",
            )
        }
        // rootfsFormat must match archive extension when both are present.
        assertThrows(IllegalArgumentException::class.java) {
            FeatherManifest.parse(
                """{"schema":1,"runtimeVersion":"r16","rootfs":"rootfs-arm64-v8a.tar.zst","rootfsFormat":"tar.xz"}""",
            )
        }
        // Malformed launch/argv/env fields must throw IllegalArgumentException (never raw JSONException).
        assertThrows(IllegalArgumentException::class.java) {
            FeatherManifest.parse(
                """{"schema":1,"runtimeVersion":"r16","rootfs":"rootfs-arm64-v8a.tar.zst","launch":"bad"}""",
            )
        }
        assertThrows(IllegalArgumentException::class.java) {
            FeatherManifest.parse(
                """{"schema":1,"runtimeVersion":"r16","rootfs":"rootfs-arm64-v8a.tar.zst","launch":{"argv":["ok",null]}}""",
            )
        }
        assertThrows(IllegalArgumentException::class.java) {
            FeatherManifest.parse(
                """{"schema":1,"runtimeVersion":"r16","rootfs":"rootfs-arm64-v8a.tar.zst","launch":{"env":{"KEY":null}}}""",
            )
        }
        // Schema 2 invalid archive/layer configurations must fail fast.
        val validSha = "a".repeat(64)
        assertThrows(IllegalArgumentException::class.java) {
            FeatherManifest.parse(
                """{"schema":2,"runtimeVersion":"r17","abi":"arm64-v8a","archives":[{"role":"base","asset":"base-arm64-v8a.tar.zst","bytes":100,"sha256":"$validSha","uncompressedBytes":200}]}""",
            )
        }
        assertThrows(IllegalArgumentException::class.java) {
            FeatherManifest.parse(
                """{"schema":2,"runtimeVersion":"r17","abi":"arm64-v8a","archives":[{"role":"engine","asset":"engine-arm64-v8a.tar.zst","bytes":50,"sha256":"$validSha","uncompressedBytes":100},{"role":"base","asset":"base-arm64-v8a.tar.zst","bytes":100,"sha256":"$validSha","uncompressedBytes":200}]}""",
            )
        }
        assertThrows(IllegalArgumentException::class.java) {
            FeatherManifest.parse(
                """{"schema":2,"runtimeVersion":"r17","abi":"arm64-v8a","archives":[{"role":"base","asset":"base-arm64-v8a.tar.zst","bytes":100,"sha256":"$validSha","uncompressedBytes":200},{"role":"base","asset":"engine-arm64-v8a.tar.zst","bytes":50,"sha256":"$validSha","uncompressedBytes":100}]}""",
            )
        }
        assertThrows(IllegalArgumentException::class.java) {
            FeatherManifest.parse(
                """{"schema":2,"runtimeVersion":"r17","abi":"arm64-v8a","rootfsFormat":"tar.xz","archives":[{"role":"base","asset":"base-arm64-v8a.tar.zst","bytes":100,"sha256":"$validSha","uncompressedBytes":200},{"role":"engine","asset":"engine-arm64-v8a.tar.zst","bytes":50,"sha256":"$validSha","uncompressedBytes":100}]}""",
            )
        }
        assertThrows(IllegalArgumentException::class.java) {
            FeatherManifest.parse(
                """{"schema":2,"runtimeVersion":"r17","abi":"arm64-v8a","archives":[{"role":"base","asset":"../escape.tar.zst","bytes":100,"sha256":"$validSha","uncompressedBytes":200},{"role":"engine","asset":"engine-arm64-v8a.tar.zst","bytes":50,"sha256":"$validSha","uncompressedBytes":100}]}""",
            )
        }
        assertThrows(IllegalArgumentException::class.java) {
            FeatherManifest.parse(
                """{"schema":2,"runtimeVersion":"r17","abi":"arm64-v8a","layers":{},"archives":[]}""",
            )
        }
    }
}
