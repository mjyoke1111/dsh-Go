package io.github.mjyoke1111.dsh_feather.runtime

import java.io.File
import org.json.JSONException
import org.json.JSONObject

data class RuntimeArchive(
    val asset: String,
    val bytes: Long,
    val sha256: String?,
    val uncompressedBytes: Long,
) {
    val isZstd: Boolean get() = asset.endsWith(".tar.zst", ignoreCase = true)
    val isXz: Boolean get() = asset.endsWith(".tar.xz", ignoreCase = true)
    val isGzip: Boolean get() = asset.endsWith(".tar.gz", ignoreCase = true)
}

/**
 * Parsed representation of a standalone DSH runtime `manifest.json`
 * (e.g. `runtime-arm64-v8a-r16/manifest.json`). Pure JVM and unit-testable.
 */
data class FeatherManifest(
    val schema: Int,
    val runtimeVersion: String,
    val abi: String,
    val archives: List<RuntimeArchive>,
    val dshVersion: String,
    val nodeVersion: String,
    val launchArgv: List<String>,
    val launchEnv: Map<String, String>,
    val raw: JSONObject,
) {
    val primaryArchive: RuntimeArchive get() = archives.first()
    val rootfsAsset: String get() = primaryArchive.asset
    val isZstd: Boolean get() = primaryArchive.isZstd
    val rootfsBytes: Long get() = archives.sumOf { it.bytes.coerceAtLeast(0L) }
    val rootfsSha256: String? get() = if (archives.size == 1) archives[0].sha256 else null
    val uncompressedBytes: Long get() = archives.sumOf { it.uncompressedBytes.coerceAtLeast(0L) }

    companion object {
        private val SHA256_REGEX = Regex("[0-9a-fA-F]{64}")
        private val SUPPORTED_ABIS = setOf("arm64-v8a", "x86_64")
        private val SUPPORTED_FORMATS = setOf("tar.zst", "tar.xz", "tar.gz")

        private fun hasSupportedArchiveExtension(asset: String): Boolean =
            asset.endsWith(".tar.zst", ignoreCase = true) ||
                asset.endsWith(".tar.xz", ignoreCase = true) ||
                asset.endsWith(".tar.gz", ignoreCase = true)

        fun load(file: File): FeatherManifest = parse(file.readText(Charsets.UTF_8))

        fun parse(text: String): FeatherManifest {
            val json = try {
                JSONObject(text)
            } catch (e: JSONException) {
                throw IllegalArgumentException("Invalid runtime manifest JSON: ${e.message}", e)
            }
            return fromJson(json)
        }

        private fun JSONObject.str(key: String): String =
            if (isNull(key)) "" else optString(key, "").trim()

        fun fromJson(json: JSONObject): FeatherManifest {
            val schema = try {
                if (json.has("schema")) json.getInt("schema") else 1
            } catch (e: Exception) {
                throw IllegalArgumentException("Invalid manifest schema field", e)
            }
            val runtimeVersion = json.str("runtimeVersion")
            require(runtimeVersion.isNotEmpty()) { "Manifest missing runtimeVersion" }

            val abi = json.str("abi")
            val archives = when (schema) {
                1 -> {
                    require(!json.has("layers")) { "Schema 1 manifest must not declare layers" }
                    val rootfs = json.str("rootfs")
                    require(rootfs.isNotEmpty()) { "Schema 1 manifest missing rootfs asset name" }
                    require(!rootfs.contains('/') && !rootfs.contains('\\')) {
                        "Invalid Schema 1 rootfs asset path: $rootfs"
                    }
                    require(hasSupportedArchiveExtension(rootfs)) {
                        "Unsupported Schema 1 rootfs archive extension: $rootfs"
                    }
                    val rootfsFormat = json.str("rootfsFormat")
                    if (rootfsFormat.isNotEmpty()) {
                        val normalizedFormat = rootfsFormat.lowercase()
                        require(normalizedFormat in SUPPORTED_FORMATS) {
                            "Unsupported Schema 1 rootfsFormat: $rootfsFormat"
                        }
                        require(rootfs.endsWith(".$normalizedFormat", ignoreCase = true)) {
                            "Manifest rootfsFormat ($rootfsFormat) does not match rootfs archive extension ($rootfs)"
                        }
                    }
                    val sha = json.str("rootfsSha256").ifEmpty { null }
                    if (sha != null) {
                        require(SHA256_REGEX.matches(sha)) { "Invalid rootfsSha256 digest" }
                    }
                    listOf(
                        RuntimeArchive(
                            asset = rootfs,
                            bytes = json.optLong("rootfsBytes", -1L),
                            sha256 = sha?.lowercase(),
                            uncompressedBytes = json.optLong("uncompressedBytes", -1L),
                        ),
                    )
                }
                2 -> {
                    require(!json.has("rootfs") && !json.has("rootfsSha256") && !json.has("rootfsFormat")) {
                        "Schema 2 manifest must not mix legacy rootfs fields"
                    }
                    require(abi in SUPPORTED_ABIS) { "Unsupported manifest ABI: $abi" }
                    val layers = json.optJSONObject("layers")
                        ?: throw IllegalArgumentException("Schema 2 manifest missing layers")
                    listOf("base", "engine").map { name ->
                        val layer = layers.optJSONObject(name)
                            ?: throw IllegalArgumentException("Schema 2 manifest missing layer: $name")
                        val asset = layer.str("asset")
                        val bytes = layer.optLong("bytes", -1L)
                        val tarBytes = layer.optLong("tarBytes", -1L)
                        val uncompressed = layer.optLong("uncompressedBytes", -1L)
                        val digest = layer.str("sha256")
                        val tarDigest = layer.str("tarSha256")
                        require(bytes > 0L && uncompressed >= 0L && tarBytes >= 0L) {
                            "Invalid layer byte counts for $name"
                        }
                        require(
                            asset in setOf("$name-$abi.tar.zst", "$name-$abi.tar.xz", "$name-$abi.tar.gz"),
                        ) {
                            "Unexpected layer asset name: $asset"
                        }
                        require(SHA256_REGEX.matches(digest) && SHA256_REGEX.matches(tarDigest)) {
                            "Invalid SHA-256 digest for layer $name"
                        }
                        RuntimeArchive(
                            asset = asset,
                            bytes = bytes,
                            sha256 = digest.lowercase(),
                            uncompressedBytes = uncompressed,
                        )
                    }
                }
                else -> throw IllegalArgumentException("Unsupported manifest schema: $schema")
            }

            if (json.has("launch") && !json.isNull("launch") && json.optJSONObject("launch") == null) {
                throw IllegalArgumentException("Invalid manifest launch section: expected JSON object")
            }
            val launch = json.optJSONObject("launch") ?: JSONObject()
            if (launch.has("argv") && !launch.isNull("argv") && launch.optJSONArray("argv") == null) {
                throw IllegalArgumentException("Invalid manifest launch.argv: expected JSON array")
            }
            val argvJson = launch.optJSONArray("argv")
            val argv = try {
                if (argvJson != null) {
                    List(argvJson.length()) { index ->
                        val item = argvJson.opt(index)
                        if (item !is String) {
                            throw IllegalArgumentException("Invalid manifest launch.argv[$index]: expected string")
                        }
                        item
                    }
                } else {
                    emptyList()
                }
            } catch (e: JSONException) {
                throw IllegalArgumentException("Invalid manifest launch.argv: ${e.message}", e)
            }
            if (launch.has("env") && !launch.isNull("env") && launch.optJSONObject("env") == null) {
                throw IllegalArgumentException("Invalid manifest launch.env: expected JSON object")
            }
            val envJson = launch.optJSONObject("env") ?: JSONObject()
            val env = linkedMapOf<String, String>()
            try {
                val keys = envJson.keys()
                while (keys.hasNext()) {
                    val key = keys.next()
                    val value = envJson.opt(key)
                    if (value !is String) {
                        throw IllegalArgumentException("Invalid manifest launch.env[$key]: expected string")
                    }
                    env[key] = value
                }
            } catch (e: JSONException) {
                throw IllegalArgumentException("Invalid manifest launch.env: ${e.message}", e)
            }

            return FeatherManifest(
                schema = schema,
                runtimeVersion = runtimeVersion,
                abi = abi.ifEmpty { "arm64-v8a" },
                archives = archives,
                dshVersion = json.str("dshVersion"),
                nodeVersion = json.str("nodeVersion"),
                launchArgv = argv,
                launchEnv = env,
                raw = json,
            )
        }
    }
}
