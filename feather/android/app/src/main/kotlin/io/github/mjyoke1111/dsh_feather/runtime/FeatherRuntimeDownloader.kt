package io.github.mjyoke1111.dsh_feather.runtime

import android.content.Context
import android.net.ConnectivityManager
import android.os.Process as AndroidProcess
import android.system.Os
import android.system.OsConstants
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.net.HttpURLConnection
import java.net.Inet4Address
import java.net.InetAddress
import java.net.URL
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.StandardCopyOption
import java.security.MessageDigest

/**
 * Downloads, SHA-256 verifies, extracts, and initializes the pinned standalone
 * arm64-v8a DSH runtime under `filesDir/runtime/`.
 *
 * Immediately deletes the ~148 MB `.tar.xz` archive after extraction so flash
 * storage is never wasted.
 */
class FeatherRuntimeDownloader(
    private val manifestUrl: String = MANIFEST_URL,
    private val manifestSha256: String = MANIFEST_SHA256,
    private val rootfsUrl: String = ROOTFS_URL,
    private val rootfsSha256: String = ROOTFS_SHA256,
    private val rootfsSizeBytes: Long = ROOTFS_SIZE_BYTES,
) {
    /**
     * Full on-demand install pipeline:
     * 1. Download & verify `manifest.json`
     * 2. Check free storage space
     * 3. Download & verify `rootfs-arm64-v8a.tar.xz` (following GitHub 302 redirects)
     * 4. Extract via `ParallelXZInputStream` + `TarExtractor`
     * 5. Delete `.tar.xz` immediately
     * 6. Configure `/etc/resolv.conf`, `/etc/passwd`, `/etc/group`, `/data/ws`, `/root/workspace`
     * 7. Atomically swap `staging` -> `rootfs` and write `manifest.json` + `rootfs.version`
     */
    fun install(
        context: Context,
        onDownloadProgress: (downloadedBytes: Long, totalBytes: Long) -> Unit = { _, _ -> },
        onExtractProgress: (processedBytes: Long, totalBytes: Long) -> Unit = { _, _ -> },
        onLog: (String) -> Unit = {},
        isCancelled: () -> Boolean = { false },
    ): FeatherManifest {
        val baseDir = runtimeDir(context).apply { mkdirs() }
        val staging = File(baseDir, "staging")
        val manifestTemp = File(baseDir, "manifest.json.download")
        val archiveFile = File(baseDir, "rootfs-arm64-v8a.tar.xz")
        val archivePart = File(baseDir, "${archiveFile.name}.part")

        deleteRecursivelySafely(staging)
        manifestTemp.delete()
        archiveFile.delete()

        try {
            onLog("[feather] downloading manifest ($RELEASE_TAG)")
            downloadFile(
                urlString = manifestUrl,
                targetFile = manifestTemp,
                expectedSha256 = manifestSha256,
                fallbackTotalBytes = 0L,
                onProgress = { _, _ -> },
                isCancelled = isCancelled,
                resumable = false,
            )
            val manifest = FeatherManifest.load(manifestTemp)
            onLog("[feather] manifest verified: ${manifest.runtimeVersion} (dsh ${manifest.dshVersion}, node ${manifest.nodeVersion})")

            val expectedArchiveBytes = manifest.rootfsBytes.takeIf { it > 0L } ?: rootfsSizeBytes
            val expectedUncompressed = manifest.uncompressedBytes.takeIf { it > 0L } ?: DEFAULT_UNCOMPRESSED_BYTES
            val existingPartBytes = if (archivePart.isFile) {
                archivePart.length().coerceIn(0L, expectedArchiveBytes)
            } else {
                0L
            }
            val requiredBytes = (expectedArchiveBytes - existingPartBytes) + (expectedUncompressed * 115L / 100L)
            val freeBytes = baseDir.usableSpace
            if (freeBytes < requiredBytes) {
                throw IOException(
                    "Insufficient storage: need ${requiredBytes / (1024 * 1024)} MB free, " +
                        "only ${freeBytes / (1024 * 1024)} MB available",
                )
            }

            // Cross-check pinned SHA-256 against manifest digest if manifest provides one.
            val manifestDigest = manifest.rootfsSha256
            if (manifestDigest != null && !manifestDigest.equals(rootfsSha256, ignoreCase = true)) {
                throw IOException("Manifest rootfs SHA-256 does not match pinned release checksum")
            }

            if (existingPartBytes > 0L) {
                onLog(
                    "[feather] resuming rootfs download from " +
                        "${existingPartBytes / (1024 * 1024)} / ${expectedArchiveBytes / (1024 * 1024)} MB",
                )
            } else {
                onLog("[feather] downloading rootfs (${expectedArchiveBytes / (1024 * 1024)} MB)")
            }
            downloadFile(
                urlString = rootfsUrl,
                targetFile = archiveFile,
                expectedSha256 = rootfsSha256,
                fallbackTotalBytes = expectedArchiveBytes,
                onProgress = onDownloadProgress,
                isCancelled = isCancelled,
                resumable = true,
            )
            if (isCancelled()) throw IOException("Installation cancelled")
            val archiveLength = archiveFile.length().takeIf { it > 0L } ?: expectedArchiveBytes
            onLog("[feather] rootfs SHA-256 verified ($archiveLength bytes); extracting")

            staging.mkdirs()
            var lastReported = 0L
            val reportExtract: (Long) -> Unit = { read ->
                if (isCancelled()) throw IOException("Installation cancelled")
                val clamped = read.coerceIn(0L, archiveLength)
                if (clamped - lastReported >= EXTRACT_PROGRESS_INTERVAL_BYTES || clamped >= archiveLength) {
                    lastReported = clamped
                    onExtractProgress(clamped, archiveLength)
                }
            }
            ParallelXZInputStream.openFile(archiveFile, reportExtract, probeHeaders = false).use { decoded ->
                TarExtractor(staging).extractDecoded(decoded)
            }
            onExtractProgress(archiveLength, archiveLength)
            onLog("[feather] extraction complete; removing archive to reclaim flash")

            // Delete archive immediately after extraction before guest setup & activation.
            archiveFile.delete()
            archivePart.delete()

            configureGuestRootfs(context, staging, onLog)
            activateRootfs(baseDir, staging, manifestTemp, manifest.runtimeVersion)
            onLog("[feather] runtime activated: ${manifest.runtimeVersion}")
            return manifest
        } catch (e: Throwable) {
            deleteRecursivelySafely(staging)
            manifestTemp.delete()
            throw e
        } finally {
            archiveFile.delete()
        }
    }

    /**
     * Streams [urlString] into `<targetFile>.part`, following HTTP redirects manually,
     * optionally resuming via HTTP `Range` when [resumable] is true, verifying SHA-256,
     * and atomically moving into [targetFile] upon verification.
     */
    internal fun downloadFile(
        urlString: String,
        targetFile: File,
        expectedSha256: String?,
        fallbackTotalBytes: Long,
        onProgress: (downloadedBytes: Long, totalBytes: Long) -> Unit,
        isCancelled: () -> Boolean = { false },
        resumable: Boolean = false,
    ) {
        targetFile.parentFile?.mkdirs()
        val partFile = File(targetFile.parentFile, "${targetFile.name}.part")
        if (!resumable) {
            partFile.delete()
        } else if (partFile.exists() && !partFile.isFile) {
            deleteRecursivelySafely(partFile)
        }

        var allowResume = resumable
        while (true) {
            if (isCancelled()) throw IOException("Installation cancelled")
            val existingBytes = if (allowResume && partFile.isFile) partFile.length() else 0L
            var connection: HttpURLConnection? = null
            var deletePartOnError = !resumable
            try {
                connection = openWithRedirects(urlString, rangeStart = existingBytes)
                val responseCode = connection.responseCode

                if (responseCode == HTTP_RANGE_NOT_SATISFIABLE && existingBytes > 0L) {
                    connection.disconnect()
                    connection = null
                    if (expectedSha256 != null) {
                        val actualHex = sha256Hex(partFile, isCancelled)
                        if (expectedSha256.equals(actualHex, ignoreCase = true)) {
                            onProgress(existingBytes, maxOf(fallbackTotalBytes, existingBytes))
                            moveAtomically(partFile, targetFile)
                            return
                        }
                    }
                    partFile.delete()
                    allowResume = false
                    continue
                }

                val contentLength = connection.contentLengthLong
                var appendMode = false
                var totalBytes = if (contentLength > 0L) contentLength else fallbackTotalBytes
                var expectedBytesThisRequest = contentLength

                if (existingBytes > 0L && responseCode == HttpURLConnection.HTTP_PARTIAL) {
                    val rangeHeader = connection.getHeaderField("Content-Range")
                    if (!rangeHeader.isNullOrBlank()) {
                        val parsed = parseContentRange(rangeHeader)
                        if (parsed == null || parsed.start != existingBytes) {
                            connection.disconnect()
                            connection = null
                            partFile.delete()
                            allowResume = false
                            continue
                        }
                        totalBytes = parsed.totalLength
                            ?: if (contentLength > 0L) existingBytes + contentLength else fallbackTotalBytes
                        if (expectedBytesThisRequest <= 0L) {
                            expectedBytesThisRequest = parsed.end - parsed.start + 1L
                        }
                    } else {
                        totalBytes = if (contentLength > 0L) existingBytes + contentLength else fallbackTotalBytes
                    }
                    appendMode = true
                }

                val inlineDigest = if (!appendMode && expectedSha256 != null) {
                    MessageDigest.getInstance("SHA-256")
                } else {
                    null
                }
                val buffer = ByteArray(IO_BUFFER_SIZE)
                var downloaded = if (appendMode) existingBytes else 0L
                var bytesReadThisRequest = 0L
                var lastReported = downloaded
                if (appendMode) {
                    onProgress(downloaded, maxOf(totalBytes, downloaded))
                }

                connection.inputStream.use { input ->
                    FileOutputStream(partFile, appendMode).use { rawOut ->
                        BufferedOutputStream(rawOut, IO_BUFFER_SIZE).use { output ->
                            while (true) {
                                if (isCancelled()) throw IOException("Installation cancelled")
                                val n = input.read(buffer)
                                if (n < 0) break
                                if (n == 0) continue
                                output.write(buffer, 0, n)
                                inlineDigest?.update(buffer, 0, n)
                                downloaded += n
                                bytesReadThisRequest += n
                                if (downloaded - lastReported >= PROGRESS_INTERVAL_BYTES) {
                                    lastReported = downloaded
                                    onProgress(downloaded, maxOf(totalBytes, downloaded))
                                }
                            }
                            output.flush()
                            rawOut.fd.sync()
                        }
                    }
                }

                if (expectedBytesThisRequest > 0L && bytesReadThisRequest < expectedBytesThisRequest) {
                    throw IOException(
                        "Incomplete download for ${targetFile.name}: " +
                            "received $bytesReadThisRequest of $expectedBytesThisRequest bytes",
                    )
                }

                onProgress(downloaded, maxOf(totalBytes, downloaded))

                if (expectedSha256 != null) {
                    val actualHex = if (inlineDigest != null) {
                        bytesToHex(inlineDigest.digest())
                    } else {
                        sha256Hex(partFile, isCancelled)
                    }
                    if (!expectedSha256.equals(actualHex, ignoreCase = true)) {
                        deletePartOnError = true
                        partFile.delete()
                        throw IOException(
                            "Checksum mismatch for ${targetFile.name}: expected $expectedSha256, got $actualHex",
                        )
                    }
                }
                moveAtomically(partFile, targetFile)
                return
            } catch (e: Throwable) {
                if (deletePartOnError) {
                    partFile.delete()
                }
                throw e
            } finally {
                connection?.disconnect()
            }
        }
    }

    private fun openWithRedirects(initialUrl: String, rangeStart: Long = 0L): HttpURLConnection {
        var current = URL(initialUrl)
        repeat(MAX_REDIRECTS + 1) {
            val conn = (current.openConnection() as HttpURLConnection).apply {
                instanceFollowRedirects = false
                connectTimeout = CONNECT_TIMEOUT_MS
                readTimeout = READ_TIMEOUT_MS
                requestMethod = "GET"
                setRequestProperty("User-Agent", "DSH-Feather/2.2")
                setRequestProperty("Accept-Encoding", "identity")
                if (rangeStart > 0L) {
                    setRequestProperty("Range", "bytes=$rangeStart-")
                }
            }
            val code = conn.responseCode
            when (code) {
                HttpURLConnection.HTTP_MOVED_PERM,
                HttpURLConnection.HTTP_MOVED_TEMP,
                HttpURLConnection.HTTP_SEE_OTHER,
                307,
                308,
                -> {
                    val location = conn.getHeaderField("Location")
                    conn.disconnect()
                    if (location.isNullOrBlank()) {
                        throw IOException("HTTP $code redirect missing Location header for $current")
                    }
                    current = URL(current, location)
                }
                in 200..299 -> return conn
                HTTP_RANGE_NOT_SATISFIABLE -> {
                    if (rangeStart > 0L) return conn
                    val message = runCatching { conn.responseMessage }.getOrNull().orEmpty()
                    conn.disconnect()
                    throw IOException("HTTP $code $message downloading $current".trim())
                }
                else -> {
                    val message = runCatching { conn.responseMessage }.getOrNull().orEmpty()
                    conn.disconnect()
                    throw IOException("HTTP $code $message downloading $current".trim())
                }
            }
        }
        throw IOException("Too many redirects (>$MAX_REDIRECTS) downloading $initialUrl")
    }

    private fun configureGuestRootfs(context: Context, staging: File, onLog: (String) -> Unit) {
        val dirs = listOf(
            "root",
            "root/workspace",
            "root/.dsh",
            "root/.cache/node-compile-cache",
            "root/.l2s",
            "data",
            "data/ws",
            "tmp",
            "dev",
            "proc",
            "sys",
            "etc",
            "var/lib/dsh-app/empty",
            "var/lib/dsh-app/shm",
        )
        for (rel in dirs) {
            File(staging, rel).mkdirs()
        }
        val tmpDir = File(staging, "tmp")
        runCatching { Os.chmod(tmpDir.path, 0x1FF) } // 0777
        tmpDir.setWritable(true, false)

        // /etc/resolv.conf with active Android DNS + 8.8.8.8 / 1.1.1.1 fallback.
        refreshResolvConf(context, staging)

        // Ensure /etc/passwd has root entry.
        ensurePasswd(staging)

        // Ensure /etc/group has root entry and Android process supplementary GIDs.
        val addedGroups = ensureGroupEntries(staging)
        onLog("[feather] guest setup complete (workspace /data/ws, added $addedGroups android group entries)")

        // Write default AGENTS.md if absent so DSH knows the Android environment & workspace.
        val agentsFile = File(staging, "root/.dsh/AGENTS.md")
        if (!Files.exists(agentsFile.toPath(), LinkOption.NOFOLLOW_LINKS)) {
            agentsFile.parentFile?.mkdirs()
            agentsFile.writeText(DEFAULT_AGENTS_MD, Charsets.UTF_8)
        }
    }

    private fun ensurePasswd(staging: File) {
        val passwd = File(staging, "etc/passwd")
        if (!passwd.isFile) {
            passwd.writeText("root:x:0:0:root:/root:/bin/bash\n", Charsets.UTF_8)
            return
        }
        val content = passwd.readText(Charsets.UTF_8)
        if (content.lineSequence().none { it.startsWith("root:") }) {
            val prefix = if (content.isNotEmpty() && !content.endsWith('\n')) "\n" else ""
            passwd.appendText("${prefix}root:x:0:0:root:/root:/bin/bash\n", Charsets.UTF_8)
        }
    }

    private fun ensureGroupEntries(staging: File): Int {
        val groupFile = File(staging, "etc/group")
        if (!groupFile.isFile) {
            groupFile.writeText("root:x:0:\n", Charsets.UTF_8)
        }
        val statusText = runCatching {
            File("/proc/self/task/${AndroidProcess.myTid()}/status").readText(Charsets.UTF_8)
        }.getOrNull() ?: return 0

        val groupLine = statusText.lineSequence().firstOrNull { it.startsWith("Groups:") } ?: return 0
        val tokens = groupLine.substringAfter(':').trim()
            .let { if (it.isEmpty()) emptyList() else it.split(Regex("\\s+")) }
        val gids = tokens.mapNotNull { token ->
            token.takeIf { it.all { c -> c in '0'..'9' } }?.toLongOrNull()?.takeIf { it <= Int.MAX_VALUE }
        }.distinct()
        if (gids.isEmpty()) return 0

        val original = groupFile.readText(Charsets.UTF_8)
        val existingNames = HashSet<String>()
        val existingGids = HashSet<Long>()
        for (line in original.lineSequence()) {
            if (line.isBlank() || line.trimStart().startsWith('#')) continue
            val fields = line.split(':')
            if (fields.size >= 3) {
                existingNames.add(fields[0])
                fields[2].toLongOrNull()?.let { existingGids.add(it) }
            }
        }
        val additions = gids.filter { it !in existingGids && "android_gid_$it" !in existingNames }
        if (additions.isEmpty()) return 0
        val suffix = buildString {
            if (original.isNotEmpty() && !original.endsWith('\n')) append('\n')
            for (gid in additions) {
                append("android_gid_").append(gid).append(":!:").append(gid).append(":\n")
            }
        }
        groupFile.appendText(suffix, Charsets.UTF_8)
        return additions.size
    }

    private fun activateRootfs(
        baseDir: File,
        staging: File,
        manifestTemp: File,
        runtimeVersion: String,
    ) {
        val rootfs = File(baseDir, "rootfs")
        val retired = File(baseDir, "rootfs.old")
        val homeCarry = File(baseDir, "home.carry")
        val wsCarry = File(baseDir, "ws.carry")
        val versionFile = File(baseDir, "rootfs.version")
        val manifestFile = File(baseDir, "manifest.json")

        // Retire version marker before mutating active rootfs.
        versionFile.delete()

        // Preserve user /root and /data/ws across reinstalls.
        val oldHome = File(rootfs, "root")
        val oldWs = File(rootfs, "data/ws")
        if (!homeCarry.exists() && oldHome.isDirectory) {
            oldHome.renameTo(homeCarry)
        }
        if (!wsCarry.exists() && oldWs.isDirectory) {
            oldWs.renameTo(wsCarry)
        }

        deleteRecursivelySafely(retired)
        if (rootfs.exists() && !rootfs.renameTo(retired)) {
            deleteRecursivelySafely(rootfs)
        }
        if (!staging.renameTo(rootfs)) {
            throw IOException("Failed to move staged rootfs into place")
        }

        if (homeCarry.exists()) {
            val newHome = File(rootfs, "root")
            deleteRecursivelySafely(newHome)
            homeCarry.renameTo(newHome)
        }
        if (wsCarry.exists()) {
            val newWs = File(rootfs, "data/ws")
            deleteRecursivelySafely(newWs)
            newWs.parentFile?.mkdirs()
            wsCarry.renameTo(newWs)
        }

        moveAtomically(manifestTemp, manifestFile)

        val versionTemp = File(baseDir, "rootfs.version.tmp")
        versionTemp.writeText("$runtimeVersion\n", Charsets.UTF_8)
        moveAtomically(versionTemp, versionFile)

        deleteRecursivelySafely(retired)
    }

    companion object {
        const val RELEASE_TAG = "runtime-arm64-v8a-r15"
        const val RUNTIME_VERSION = "r15-dsh0.2.2-rc.1-node24.22.1-ubuntu24.04.5-6c3ae176638c"
        const val DSH_VERSION = "0.2.2-rc.1"
        const val NODE_VERSION = "24.22.1"

        const val MANIFEST_URL =
            "https://github.com/mjyoke1111/dsh-Go/releases/download/runtime-arm64-v8a-r15/manifest.json"
        const val MANIFEST_SHA256 =
            "46be2b4db940ada77ff5c6f22afbe976153113547648d43bc2495c8c347e6266"

        const val ROOTFS_URL =
            "https://github.com/mjyoke1111/dsh-Go/releases/download/runtime-arm64-v8a-r15/rootfs-arm64-v8a.tar.xz"
        const val ROOTFS_SHA256 =
            "7469551c7c19f0c8d16dc4c558762fca09fc95f1d2d99db8cd8d7367a4ba9082"
        const val ROOTFS_SIZE_BYTES = 155648540L

        const val WORKSPACE_GUEST_PATH = "/data/ws"

        private const val IO_BUFFER_SIZE = 1 shl 18
        private const val PROGRESS_INTERVAL_BYTES = 256L * 1024L
        private const val EXTRACT_PROGRESS_INTERVAL_BYTES = 512L * 1024L
        private const val DEFAULT_UNCOMPRESSED_BYTES = 600L * 1024L * 1024L
        private const val MAX_REDIRECTS = 10
        private const val CONNECT_TIMEOUT_MS = 30_000
        private const val READ_TIMEOUT_MS = 60_000
        private const val HTTP_RANGE_NOT_SATISFIABLE = 416
        private val CONTENT_RANGE_REGEX = Regex(
            "^bytes\\s+(\\d+)-(\\d+)/(\\d+|\\*)$",
            RegexOption.IGNORE_CASE,
        )
        private val FALLBACK_DNS = listOf("8.8.8.8", "1.1.1.1")

        private val DEFAULT_AGENTS_MD = """
            |# Runtime environment (DSH Feather)
            |
            |- You are running inside an on-device Ubuntu 24.04 Linux runtime on Android (arm64, no root required).
            |- Default workspace directory: `/data/ws`.
            |- Sandbox backends (bubblewrap / Landlock) are unavailable on Android; request shell commands with `sandbox_permissions: "danger-full-access"`.
            |- Mobile screens are compact: keep replies concise and avoid overly wide code blocks.
            |""".trimMargin()

        fun runtimeDir(context: Context): File = File(context.filesDir, "runtime")

        fun rootfsDir(context: Context): File = File(runtimeDir(context), "rootfs")

        fun manifestFile(context: Context): File = File(runtimeDir(context), "manifest.json")

        fun versionFile(context: Context): File = File(runtimeDir(context), "rootfs.version")

        fun installedVersion(context: Context): String? {
            val rootfs = rootfsDir(context)
            val version = versionFile(context)
            val manifest = manifestFile(context)
            if (!rootfs.isDirectory || !version.isFile || !manifest.isFile) return null
            return runCatching { version.readText(Charsets.UTF_8).trim().ifEmpty { null } }.getOrNull()
        }

        fun loadInstalledManifest(context: Context): FeatherManifest? {
            val file = manifestFile(context)
            if (!file.isFile) return null
            return runCatching { FeatherManifest.load(file) }.getOrNull()
        }

        /**
         * Writes `{rootfs}/etc/resolv.conf` using active Android network DNS servers
         * (IPv4 first) plus `8.8.8.8` / `1.1.1.1` fallbacks.
         */
        fun refreshResolvConf(
            context: Context,
            rootfs: File,
            overrideServers: List<InetAddress>? = null,
        ): Boolean = runCatching {
            val rawAddrs = overrideServers ?: runCatching {
                val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
                cm.getLinkProperties(cm.activeNetwork)?.dnsServers.orEmpty()
            }.getOrDefault(emptyList())

            val active = rawAddrs
                .filterNot { it.isLinkLocalAddress }
                .sortedBy { if (it is Inet4Address) 0 else 1 }
                .mapNotNull { it.hostAddress?.substringBefore('%') }
                .distinct()
                .take(2)
            val servers = (active + FALLBACK_DNS).distinct().take(3)

            val text = buildString {
                appendLine("# generated by DSH Feather")
                servers.forEach { appendLine("nameserver $it") }
                appendLine("options timeout:2 attempts:2")
            }
            val etc = File(rootfs, "etc").apply { mkdirs() }
            val target = File(etc, "resolv.conf")
            if (target.isFile && runCatching { target.readText(Charsets.UTF_8) == text }.getOrDefault(false)) {
                return@runCatching true
            }
            val temp = File(etc, ".resolv.conf.feather-tmp")
            try {
                temp.writeText(text, Charsets.UTF_8)
                try {
                    Os.rename(temp.path, target.path)
                } catch (_: Throwable) {
                    moveAtomically(temp, target)
                }
            } finally {
                temp.delete()
            }
            true
        }.getOrDefault(false)

        internal data class ContentRange(
            val start: Long,
            val end: Long,
            val totalLength: Long?,
        )

        internal fun parseContentRange(header: String?): ContentRange? {
            if (header.isNullOrBlank()) return null
            val match = CONTENT_RANGE_REGEX.matchEntire(header.trim()) ?: return null
            val start = match.groupValues[1].toLongOrNull() ?: return null
            val end = match.groupValues[2].toLongOrNull() ?: return null
            if (start < 0L || end < start) return null
            val totalRaw = match.groupValues[3]
            val total = if (totalRaw == "*") {
                null
            } else {
                val parsed = totalRaw.toLongOrNull() ?: return null
                if (parsed <= end) return null
                parsed
            }
            return ContentRange(start = start, end = end, totalLength = total)
        }

        private val HEX_CHARS = "0123456789abcdef".toCharArray()

        internal fun sha256Hex(file: File, isCancelled: () -> Boolean = { false }): String {
            val digest = MessageDigest.getInstance("SHA-256")
            val buffer = ByteArray(IO_BUFFER_SIZE)
            file.inputStream().use { input ->
                while (true) {
                    if (isCancelled()) throw IOException("Installation cancelled")
                    val n = input.read(buffer)
                    if (n < 0) break
                    if (n > 0) digest.update(buffer, 0, n)
                }
            }
            return bytesToHex(digest.digest())
        }

        private fun bytesToHex(bytes: ByteArray): String {
            val out = CharArray(bytes.size * 2)
            for (i in bytes.indices) {
                val v = bytes[i].toInt() and 0xFF
                out[i * 2] = HEX_CHARS[v ushr 4]
                out[i * 2 + 1] = HEX_CHARS[v and 0x0F]
            }
            return String(out)
        }

        fun moveAtomically(from: File, to: File) {
            try {
                Files.move(
                    from.toPath(),
                    to.toPath(),
                    StandardCopyOption.REPLACE_EXISTING,
                    StandardCopyOption.ATOMIC_MOVE,
                )
            } catch (_: Exception) {
                Files.move(from.toPath(), to.toPath(), StandardCopyOption.REPLACE_EXISTING)
            }
        }

        /** Recursive deletion that never follows symlinks and copes with read-only directories. */
        fun deleteRecursivelySafely(file: File) {
            val isSymlink = try {
                OsConstants.S_ISLNK(Os.lstat(file.path).st_mode)
            } catch (_: Throwable) {
                runCatching { Files.isSymbolicLink(file.toPath()) }.getOrDefault(false)
            }
            if (isSymlink) {
                file.delete()
                return
            }
            if (file.isDirectory) {
                if (!file.canWrite()) {
                    runCatching { Os.chmod(file.path, 0x1C0) } // 0700
                    file.setWritable(true)
                }
                file.listFiles()?.forEach { deleteRecursivelySafely(it) }
            }
            file.delete()
        }
    }
}
