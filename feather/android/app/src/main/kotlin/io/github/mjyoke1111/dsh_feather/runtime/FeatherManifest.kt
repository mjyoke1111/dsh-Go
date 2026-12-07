package io.github.mjyoke1111.dsh_feather.runtime

import java.io.File
import org.json.JSONException
import org.json.JSONObject

data class RuntimeArchive(
    val asset: String,
    val bytes: Long,
    val sha256: String?,
    val uncompressedBytes: Long,
    val role: String? = null,
) {
    val isZstd: Boolean get() = asset.endsWith(".tar.zst", ignoreCase = true)
    val isXz: Boolean get() = asset.endsWith(".tar.xz", ignoreCase = true)
    val isGzip: Boolean get() = asset.endsWith(".tar.gz", ignoreCase = true)
}

/**
 * Parsed representation of a standalone DSH runtime `manifest.json`
 * (Schema 1 single-archive or Schema 2 layered `base` + `engine`).
 * Pure JVM and unit-testable.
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
    val totalBytes: Long get() = archives.sumOf { it.bytes.coerceAtLeast(0L) }
    val rootfsBytes: Long get() = totalBytes
    val rootfsSha256: String? get() = if (archives.size == 1) archives[0].sha256 else null
    val uncompressedBytes: Long get() = archives.sumOf { it.uncompressedBytes.coerceAtLeast(0L) }
    val isLayered: Boolean get() = schema >= 2 && archives.size >= 2
    val baseArchive: RuntimeArchive?
        get() = archives.firstOrNull { it.role.equals("base", ignoreCase = true) }
            ?: if (isLayered) archives.firstOrNull() else null
    val engineArchive: RuntimeArchive?
        get() = archives.firstOrNull { it.role.equals("engine", ignoreCase = true) }
            ?: if (isLayered && archives.size >= 2) archives[1] else null

    companion object {
        internal val SHA256_REGEX = Regex("[0-9a-fA-F]{64}")
        private val ROLE_REGEX = Regex("[a-z0-9][a-z0-9_-]{0,31}")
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
                    require(!json.has("layers") && !json.has("archives")) {
                        "Schema 1 manifest must not declare layers or archives"
                    }
                    val rootfs = json.str("rootfs")
                    require(rootfs.isNotEmpty()) { "Schema 1 manifest missing rootfs asset name" }
                    require(!rootfs.contains('/') && !rootfs.contains('\\') && !rootfs.contains("..")) {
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
                            role = null,
                        ),
                    )
                }
                2 -> {
                    require(!json.has("rootfs") && !json.has("rootfsSha256")) {
                        "Schema 2 manifest must not mix legacy rootfs fields"
                    }
                    require(abi in SUPPORTED_ABIS) { "Unsupported manifest ABI: $abi" }
                    val rootfsFormat = json.str("rootfsFormat")
                    val normalizedFormat = if (rootfsFormat.isNotEmpty()) {
                        val lower = rootfsFormat.lowercase()
                        require(lower in SUPPORTED_FORMATS) {
                            "Unsupported Schema 2 rootfsFormat: $rootfsFormat"
                        }
                        lower
                    } else {
                        null
                    }
                    val hasLayers = json.has("layers") && !json.isNull("layers")
                    val hasArchives = json.has("archives") && !json.isNull("archives")
                    require(!(hasLayers && hasArchives)) {
                        "Schema 2 manifest must not declare both layers and archives"
                    }
                    require(hasLayers || hasArchives) {
                        "Schema 2 manifest missing layers or archives"
                    }

                    val parsedArchives = if (hasLayers) {
                        val layers = json.optJSONObject("layers")
                            ?: throw IllegalArgumentException("Schema 2 manifest missing layers")
                        listOf("base", "engine").map { name ->
                            val layer = layers.optJSONObject(name)
                                ?: throw IllegalArgumentException("Schema 2 manifest missing layer: $name")
                            val asset = layer.str("asset")
                            val bytes = layer.optLong("bytes", -1L)
                            val uncompressed = layer.optLong("uncompressedBytes", -1L)
                            val digest = layer.str("sha256")
                            require(bytes > 0L && uncompressed >= 0L) {
                                "Invalid layer byte counts for $name"
                            }
                            if (layer.has("tarBytes") && !layer.isNull("tarBytes")) {
                                require(layer.optLong("tarBytes", -1L) >= 0L) {
                                    "Invalid tarBytes for layer $name"
                                }
                            }
                            require(
                                asset in setOf("$name-$abi.tar.zst", "$name-$abi.tar.xz", "$name-$abi.tar.gz"),
                            ) {
                                "Unexpected layer asset name: $asset"
                            }
                            require(SHA256_REGEX.matches(digest)) {
                                "Invalid SHA-256 digest for layer $name"
                            }
                            if (layer.has("tarSha256") && !layer.isNull("tarSha256")) {
                                val tarDigest = layer.str("tarSha256")
                                require(SHA256_REGEX.matches(tarDigest)) {
                                    "Invalid tarSha256 digest for layer $name"
                                }
                            }
                            RuntimeArchive(
                                asset = asset,
                                bytes = bytes,
                                sha256 = digest.lowercase(),
                                uncompressedBytes = uncompressed,
                                role = name,
                            )
                        }
                    } else {
                        val archivesArr = json.optJSONArray("archives")
                            ?: throw IllegalArgumentException(
                                "Schema 2 manifest invalid archives: expected JSON array",
                            )
                        require(archivesArr.length() >= 2) {
                            "Schema 2 manifest archives must contain at least 2 layers"
                        }
                        val seenRoles = HashSet<String>()
                        val seenAssets = HashSet<String>()
                        val list = List(archivesArr.length()) { index ->
                            val item = archivesArr.optJSONObject(index)
                                ?: throw IllegalArgumentException(
                                    "Invalid manifest archives[$index]: expected JSON object",
                                )
                            val role = item.str("role").lowercase().ifEmpty { null }
                            if (role != null) {
                                require(ROLE_REGEX.matches(role)) {
                                    "Invalid archive role at index $index: $role"
                                }
                                require(seenRoles.add(role)) {
                                    "Duplicate archive role in manifest: $role"
                                }
                            }
                            val asset = item.str("asset")
                            require(asset.isNotEmpty()) { "Manifest archives[$index] missing asset name" }
                            require(!asset.contains('/') && !asset.contains('\\') && !asset.contains("..")) {
                                "Invalid Schema 2 archive asset path: $asset"
                            }
                            require(hasSupportedArchiveExtension(asset)) {
                                "Unsupported Schema 2 archive extension: $asset"
                            }
                            require(seenAssets.add(asset)) {
                                "Duplicate archive asset in manifest: $asset"
                            }
                            val bytes = item.optLong("bytes", -1L)
                            val uncompressed = item.optLong("uncompressedBytes", -1L)
                            require(bytes > 0L && uncompressed >= 0L) {
                                "Invalid archive byte counts for $asset"
                            }
                            if (item.has("tarBytes") && !item.isNull("tarBytes")) {
                                require(item.optLong("tarBytes", -1L) >= 0L) {
                                    "Invalid tarBytes for archive $asset"
                                }
                            }
                            val digest = item.str("sha256")
                            require(SHA256_REGEX.matches(digest)) {
                                "Invalid SHA-256 digest for archive $asset"
                            }
                            if (item.has("tarSha256") && !item.isNull("tarSha256")) {
                                val tarDigest = item.str("tarSha256")
                                require(SHA256_REGEX.matches(tarDigest)) {
                                    "Invalid tarSha256 digest for archive $asset"
                                }
                            }
                            RuntimeArchive(
                                asset = asset,
                                bytes = bytes,
                                sha256 = digest.lowercase(),
                                uncompressedBytes = uncompressed,
                                role = role,
                            )
                        }
                        val baseIdx = list.indexOfFirst { it.role == "base" }
                        val engineIdx = list.indexOfFirst { it.role == "engine" }
                        if (baseIdx >= 0 && engineIdx >= 0) {
                            require(baseIdx < engineIdx) {
                                "Schema 2 manifest base layer must precede engine layer"
                            }
                        }
                        list
                    }

                    if (normalizedFormat != null) {
                        for (archive in parsedArchives) {
                            require(archive.asset.endsWith(".$normalizedFormat", ignoreCase = true)) {
                                "Manifest rootfsFormat ($rootfsFormat) does not match archive extension (${archive.asset})"
                            }
                        }
                    }
                    parsedArchives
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
