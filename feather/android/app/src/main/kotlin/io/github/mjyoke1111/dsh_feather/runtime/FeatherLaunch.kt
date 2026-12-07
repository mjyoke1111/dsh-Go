package io.github.mjyoke1111.dsh_feather.runtime

import java.io.DataInputStream
import java.io.EOFException
import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.net.InetAddress
import java.net.ServerSocket
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.file.DirectoryIteratorException
import java.nio.file.FileAlreadyExistsException
import java.nio.file.FileVisitResult
import java.nio.file.Files
import java.nio.file.InvalidPathException
import java.nio.file.LinkOption
import java.nio.file.NoSuchFileException
import java.nio.file.NotLinkException
import java.nio.file.Path
import java.nio.file.SecureDirectoryStream
import java.nio.file.SimpleFileVisitor
import java.nio.file.StandardCopyOption
import java.nio.file.attribute.BasicFileAttributeView
import java.nio.file.attribute.BasicFileAttributes
import java.security.MessageDigest
import java.security.SecureRandom

/**
 * Lean, self-contained launcher planner for DSH Feather supporting:
 * 1. Direct glibc loader execution (`direct`) when the rootfs supports it
 * 2. Tawcroot seccomp/SIGSYS execution (`tawcroot`) when `libtawcroot.so` is bundled on API 29+
 * 3. PRoot compatible execution (`proot`) via `libproot.so`
 */
object FeatherLaunch {
    const val DIRECT_PRELOAD = "opt/dsh-go/direct/preload.mjs"
    const val PROOT_DNS = "/opt/dsh-go/direct/proot-dns.mjs"
    const val TAWCROOT_LIBRARY = "libtawcroot.so"
    const val GUEST_ENV_PLACEHOLDER = "{GUEST_ENV}"
    const val DEFAULT_PORT = 3080

    private const val DIRECT_OWNED = "opt/dsh-app/direct"
    internal const val PREPARED_FINGERPRINT_FILE = ".prepared.v1"
    private const val ALIAS_MARKER = ".dsh-go-direct-path-alias"
    private const val TAWC_LINK_PREFIX = "tawcroot:link:"
    private const val TAWC_TEMP_PREFIX = ".dsh-feather-tawc-"
    private const val TAWC_BATCH_SIZE = 2000

    private val PROOT_TMP_NAME = Regex("proot-([1-9][0-9]*)-[A-Za-z0-9]{6}")
    private val TAWC_TOKEN = Regex("[0-9]+(-[0-9]+)?")
    private val TAWC_TEMP = Regex("""\.dsh-feather-tawc-[0-9a-f]{16}\.tmp""")
    private val TAWC_DEVICES = listOf("null", "zero", "full", "urandom", "tty", "ptmx", "pts")
    private val TAWC_MOUNT_POINTS = setOf("system", "apex", "sdcard", "storage", "dev", "proc", "sys")

    enum class LaunchMethod(val wire: String) {
        DIRECT("direct"),
        TAWCROOT("tawcroot"),
        PROOT("proot"),
    }

    data class Mount(val host: String, val guest: String)
    data class TawcrootDevView(val directory: String, val links: Map<String, String>)

    data class LaunchPlan(
        val method: LaunchMethod,
        val argv: List<String>,
        val environment: Map<String, String>,
        val cwd: File,
        val port: Int,
        val devView: TawcrootDevView? = null,
    )

    class TawcrootUnsupported(reason: String) : IllegalArgumentException("tawcroot unsupported ($reason)")

    private data class DirectPreparedKey(
        val runtimeVersion: String,
        val rootPath: String,
        val nativeLibraryDir: String,
        val abi: String,
        val hostShell: String,
        val guestPath: String,
        val prootArgv: List<String>,
        val prootHostEnv: List<Pair<String, String?>>,
    )

    private data class DirectPreparedCache(
        val key: DirectPreparedKey,
        val mounts: List<Mount>,
        val bin: String,
        val loader: String,
        val libraries: String,
        val node: String,
        val preload: String,
    )

    @Volatile
    private var cachedDirect: DirectPreparedCache? = null

    fun clearPreparedDirectCache(rootfs: File? = null) {
        cachedDirect = null
        if (rootfs != null) {
            runCatching {
                Files.deleteIfExists(File(rootfs, "$DIRECT_OWNED/$PREPARED_FINGERPRINT_FILE").toPath())
            }
        }
    }

    fun pickPort(): Int {
        for (candidate in DEFAULT_PORT..DEFAULT_PORT + 20) {
            try {
                ServerSocket(candidate, 1, InetAddress.getByName("127.0.0.1")).close()
                return candidate
            } catch (_: Exception) {
            }
        }
        return ServerSocket(0, 1, InetAddress.getByName("127.0.0.1")).use { it.localPort }
    }

    fun loaderPath(abi: String): String = when (abi) {
        "arm64-v8a" -> "usr/lib/aarch64-linux-gnu/ld-linux-aarch64.so.1"
        "x86_64" -> "usr/lib/x86_64-linux-gnu/ld-linux-x86-64.so.2"
        else -> error("direct engine: unsupported ABI $abi")
    }

    fun directUnavailable(rootfs: File, abi: String): String? = when {
        abi !in setOf("arm64-v8a", "x86_64") -> "unsupportedAbi"
        !File(rootfs, DIRECT_PRELOAD).isFile ||
            !File(rootfs, "opt/dsh-go/direct/dns.mjs").isFile ||
            !File(rootfs, "opt/dsh-go/direct/modules.mjs").isFile ||
            !File(rootfs, "opt/dsh-go/direct/native-addons.json").isFile -> "runtimeUpdateRequired"
        !File(rootfs, loaderPath(abi)).canExecute() ||
            !File(rootfs, "opt/node/bin/node").canExecute() -> "runtimeIncomplete"
        else -> null
    }

    /** Direct launch requires PRoot's `.l2s` hard-link backing store to be absent or empty. */
    fun directCompatibilityReason(rootfs: File): String? = try {
        val backing = File(rootfs, "root/.l2s").toPath()
        val attrs = Files.readAttributes(backing, BasicFileAttributes::class.java, LinkOption.NOFOLLOW_LINKS)
        if (!attrs.isDirectory) "incompatibleFiles"
        else Files.newDirectoryStream(backing).use { if (it.iterator().hasNext()) "incompatibleFiles" else null }
    } catch (_: NoSuchFileException) {
        null
    } catch (_: Exception) {
        "incompatibleFiles"
    }

    fun tawcrootUnavailable(nativeLibraryDir: String, apiLevel: Int): String? = when {
        apiLevel < 29 -> "tawcrootApiTooOld"
        !File(nativeLibraryDir, TAWCROOT_LIBRARY).isFile -> "tawcrootNotBundled"
        else -> null
    }

    fun selectMethod(
        rootfs: File,
        abi: String,
        nativeLibraryDir: String,
        apiLevel: Int,
        directFailed: Boolean = false,
        tawcFailed: Boolean = false,
    ): LaunchMethod = when {
        !directFailed && directUnavailable(rootfs, abi) == null && directCompatibilityReason(rootfs) == null ->
            LaunchMethod.DIRECT
        !tawcFailed && tawcrootUnavailable(nativeLibraryDir, apiLevel) == null ->
            LaunchMethod.TAWCROOT
        else -> LaunchMethod.PROOT
    }

    /**
     * Composes the full launch command & environment from [manifest] and chooses
     * `direct` -> `tawcroot` -> `proot` cleanly with automatic fallback.
     */
    fun prepareLaunch(
        manifest: FeatherManifest,
        rootfs: File,
        nativeLibraryDir: String,
        filesDir: File,
        prootTmpDir: File,
        guestEnv: Map<String, String>,
        port: Int,
        apiLevel: Int,
        directFailed: Boolean = false,
        tawcFailed: Boolean = false,
        onLog: (String) -> Unit = {},
        preferredMethod: LaunchMethod? = null,
    ): LaunchPlan {
        val canonicalRoot = rootfs.canonicalFile
        val rootPath = canonicalRoot.path
        val vars = mapOf(
            "{NATIVE_LIB_DIR}" to nativeLibraryDir,
            "{ROOTFS}" to rootPath,
            "{TMP}" to prootTmpDir.absolutePath,
            "{FILES_DIR}" to filesDir.absolutePath,
            "{PORT}" to port.toString(),
        )
        fun expand(s: String): String = vars.entries.fold(s) { acc, (k, v) -> acc.replace(k, v) }

        val templateArgv = manifest.launchArgv.ifEmpty { defaultLaunchArgv(canonicalRoot) }
        val hasProotDns = File(canonicalRoot, PROOT_DNS.removePrefix("/")).isFile

        fun buildArgvAndHostEnv(forDirect: Boolean): Pair<List<String>, Map<String, String>> {
            val prootArgvTemplate = prootArguments(canonicalRoot, templateArgv, direct = forDirect)
            val effectiveGuestEnv = LinkedHashMap(guestEnv).apply {
                put("DSH_GO_RUNTIME_ROOT", rootPath)
                if (!forDirect && hasProotDns) {
                    put("NODE_OPTIONS", prootNodeOptions(get("NODE_OPTIONS")))
                }
            }
            val argv = ArrayList<String>()
            var guestEnvPlaced = false
            for (arg in prootArgvTemplate) {
                if (arg == GUEST_ENV_PLACEHOLDER) {
                    effectiveGuestEnv.forEach { (k, v) -> argv += "$k=$v" }
                    guestEnvPlaced = true
                } else {
                    argv += expand(arg)
                }
            }
            val hostEnv = linkedMapOf(
                "PATH" to "/system/bin:/system/xbin",
                "HOME" to filesDir.absolutePath,
                "TMPDIR" to prootTmpDir.absolutePath,
                "ANDROID_ROOT" to (System.getenv("ANDROID_ROOT") ?: "/system"),
                "ANDROID_DATA" to (System.getenv("ANDROID_DATA") ?: "/data"),
                "PROOT_TMP_DIR" to prootTmpDir.absolutePath,
                "PROOT_LOADER" to "$nativeLibraryDir/libproot-loader.so",
                "PROOT_L2S_DIR" to "$rootPath/root/.l2s",
                "LD_LIBRARY_PATH" to nativeLibraryDir,
            )
            manifest.launchEnv.forEach { (k, v) -> hostEnv[k] = expand(v) }
            if (!guestEnvPlaced) hostEnv.putAll(effectiveGuestEnv)
            return argv to hostEnv
        }

        val cached = cachedDirect
        val warmDirectHit = !directFailed &&
            cached != null &&
            cached.key.runtimeVersion == manifest.runtimeVersion &&
            cached.key.rootPath == rootPath &&
            cached.key.nativeLibraryDir == nativeLibraryDir &&
            cached.key.abi == manifest.abi &&
            hasGeneratedConfig(canonicalRoot) &&
            directCompatibilityReason(canonicalRoot) == null

        val preferred = preferredMethod ?: if (warmDirectHit) {
            LaunchMethod.DIRECT
        } else {
            selectMethod(canonicalRoot, manifest.abi, nativeLibraryDir, apiLevel, directFailed, tawcFailed)
        }

        if (preferred == LaunchMethod.DIRECT) {
            if (tawcrootLinksPending(canonicalRoot)) {
                untangleTawcrootLinks(canonicalRoot, onLog)
            }
            val (directProotArgv, directHostEnv) = buildArgvAndHostEnv(forDirect = true)
            try {
                return prepareDirect(
                    rootfs = canonicalRoot,
                    abi = manifest.abi,
                    argv = directProotArgv,
                    hostEnv = directHostEnv,
                    port = port,
                    runtimeVersion = manifest.runtimeVersion,
                    nativeLibraryDir = nativeLibraryDir,
                    skipAvailabilityCheck = true,
                )
            } catch (e: Exception) {
                clearPreparedDirectCache(canonicalRoot)
                onLog("[feather] direct launch preparation failed (${e.message ?: e.javaClass.simpleName}); falling back")
            }
        }

        val (prootArgv, prootHostEnv) = buildArgvAndHostEnv(forDirect = false)

        val canUseTawc = !tawcFailed && tawcrootUnavailable(nativeLibraryDir, apiLevel) == null
        if (preferred == LaunchMethod.TAWCROOT || (preferred == LaunchMethod.DIRECT && canUseTawc)) {
            try {
                val tawcPlan = prepareTawcroot(rootPath, nativeLibraryDir, prootArgv, prootHostEnv, port)
                tawcPlan.devView?.let { writeDevView(it) }
                return tawcPlan
            } catch (e: Exception) {
                onLog("[feather] tawcroot fallback: ${e.message ?: e.javaClass.simpleName}; using proot")
            }
        }

        if (tawcrootLinksPending(canonicalRoot)) {
            untangleTawcrootLinks(canonicalRoot, onLog)
        }
        return LaunchPlan(
            method = LaunchMethod.PROOT,
            argv = prootArgv,
            environment = prootHostEnv,
            cwd = filesDir,
            port = port,
        )
    }

    private fun defaultLaunchArgv(rootfs: File): List<String> {
        val patchPath = "/etc/dsh-app/dsh-web.patch.yml"
        val patchArg = if (File(rootfs, patchPath.removePrefix("/")).isFile) "--patch $patchPath " else ""
        return listOf(
            "{NATIVE_LIB_DIR}/libproot.so",
            "--kill-on-exit", "--link2symlink", "--sysvipc", "-L", "-0",
            "--rootfs={ROOTFS}", "--cwd=/root",
            "-b", "/dev",
            "-b", "/dev/urandom:/dev/random",
            "-b", "/proc",
            "-b", "/proc/self/fd:/dev/fd",
            "-b", "/proc/self/fd/0:/dev/stdin",
            "-b", "/proc/self/fd/1:/dev/stdout",
            "-b", "/proc/self/fd/2:/dev/stderr",
            "-b", "/sys",
            "-b", "{ROOTFS}/var/lib/dsh-app/empty:/sys/fs/selinux",
            "-b", "{ROOTFS}/var/lib/dsh-app/shm:/dev/shm",
            "-b", "/system",
            "-b", "/apex",
            "/usr/bin/env", "-i",
            "HOME=/root", "USER=root", "LOGNAME=root", "SHELL=/bin/bash",
            "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
            "LANG=C.UTF-8", "TERM=xterm-256color", "TMPDIR=/tmp",
            "DSH_HOME=/root/.dsh",
            "XDG_DATA_DIRS=/usr/local/share:/usr/share:/system",
            "UV_USE_IO_URING=0",
            "NARB_DISABLE_NATIVE_CACHE=1",
            "NODE_OPTIONS=--dns-result-order=ipv4first",
            GUEST_ENV_PLACEHOLDER,
            "/bin/sh", "-c",
            "echo \$\$ > /tmp/dsh-web.pid; exec /usr/local/bin/dsh web ${patchArg}--host 127.0.0.1 --port {PORT} --no-open",
        )
    }

    private fun prootNodeOptions(nodeOptions: String?): String {
        val trimmed = nodeOptions?.trim().orEmpty()
        if (trimmed.contains(PROOT_DNS)) return trimmed
        return listOfNotNull(trimmed.ifEmpty { null }, "--import=$PROOT_DNS").joinToString(" ")
    }

    private fun samePathBind(rootfs: File): String {
        val path = rootfs.canonicalPath
        require(':' !in path && '\n' !in path && '\u0000' !in path) { "direct engine: invalid rootfs path" }
        return "$path:$path"
    }

    private fun hasGeneratedConfig(rootfs: File): Boolean =
        listOf("opt", "opt/dsh-app", DIRECT_OWNED).all {
            Files.isDirectory(File(rootfs, it).toPath(), LinkOption.NOFOLLOW_LINKS)
        } && Files.isRegularFile(File(rootfs, "$DIRECT_OWNED/config.json").toPath(), LinkOption.NOFOLLOW_LINKS)

    private fun directPreparedFingerprint(key: DirectPreparedKey): String {
        val digest = MessageDigest.getInstance("SHA-256")
        fun feed(value: String?) {
            if (value == null) {
                digest.update(byteArrayOf(0))
            } else {
                val bytes = value.toByteArray(Charsets.UTF_8)
                val header = ByteBuffer.allocate(5).order(ByteOrder.BIG_ENDIAN)
                    .put(1.toByte())
                    .putInt(bytes.size)
                    .array()
                digest.update(header)
                digest.update(bytes)
            }
        }
        feed("feather-direct-prepared-v1")
        feed(key.runtimeVersion)
        feed(key.rootPath)
        feed(key.nativeLibraryDir)
        feed(key.abi)
        feed(key.hostShell)
        feed(key.guestPath)
        feed(key.prootArgv.size.toString())
        for (arg in key.prootArgv) feed(arg)
        feed(key.prootHostEnv.size.toString())
        for ((k, v) in key.prootHostEnv) {
            feed(k)
            feed(v)
        }
        return digest.digest().joinToString("") { "%02x".format(it) } + "\n"
    }

    private fun hasMatchingPreparedFingerprint(root: File, expectedFingerprint: String): Boolean = runCatching {
        if (!hasGeneratedConfig(root)) return@runCatching false
        val fpFile = File(root, "$DIRECT_OWNED/$PREPARED_FINGERPRINT_FILE")
        val fpPath = fpFile.toPath()
        Files.isRegularFile(fpPath, LinkOption.NOFOLLOW_LINKS) &&
            fpFile.length() <= 256L &&
            fpFile.readText(Charsets.UTF_8) == expectedFingerprint
    }.getOrDefault(false)

    private fun markerText(rootfs: File): String = "v1\n${rootfs.canonicalPath}\n"

    private fun hasAliasMarker(rootfs: File, home: File = File(rootfs, "root")): Boolean = runCatching {
        val marker = File(home, ALIAS_MARKER)
        Files.isDirectory(home.toPath(), LinkOption.NOFOLLOW_LINKS) &&
            Files.isRegularFile(marker.toPath(), LinkOption.NOFOLLOW_LINKS) &&
            marker.length() <= 4096L && marker.readText(Charsets.UTF_8) == markerText(rootfs)
    }.getOrDefault(false)

    private fun preservePhysicalAlias(rootfs: File, home: File = File(rootfs, "root")) {
        if (!hasGeneratedConfig(rootfs) && !hasAliasMarker(rootfs, home)) return
        if (!home.exists() && !Files.isSymbolicLink(home.toPath())) return
        check(Files.isDirectory(home.toPath(), LinkOption.NOFOLLOW_LINKS)) {
            "direct engine: cannot preserve paths through symlinked home"
        }
        writeAtomic(File(home, ALIAS_MARKER), markerText(rootfs))
    }

    private fun prootArguments(rootfs: File, argv: List<String>, direct: Boolean): List<String> {
        val envAt = argv.indexOf("/usr/bin/env")
        if (envAt < 1) return argv
        val same = samePathBind(rootfs)
        val aliases = setOf(same, "{ROOTFS}:{ROOTFS}")
        val configured = hasGeneratedConfig(rootfs) || hasAliasMarker(rootfs)
        val result = ArrayList<String>()
        var at = 0
        while (at < envAt) {
            val arg = argv[at]
            if ((arg == "-b" || arg == "--bind") && at + 1 < envAt && argv[at + 1] in aliases) {
                at += 2
                continue
            }
            if (arg.startsWith("--bind=") && arg.substringAfter('=') in aliases) {
                at++
                continue
            }
            result += arg
            at++
        }
        if (direct || configured) result.addAll(listOf("-b", same))
        result.addAll(argv.drop(envAt))
        return result
    }

    private fun parseMounts(argv: List<String>, root: String): List<Mount> {
        val found = linkedMapOf<String, Mount>()
        var at = 0
        while (at < argv.size) {
            val arg = argv[at++]
            val value = when {
                arg == "-b" || arg == "--bind" -> argv.getOrNull(at++) ?: error("direct engine: missing bind value")
                arg.startsWith("--bind=") -> arg.substringAfter('=')
                else -> continue
            }
            val parts = value.split(':')
            require(parts.size in 1..2 && parts.all { File(it).isAbsolute }) { "direct engine: unsupported bind" }
            val host = parts[0].trimEnd('/').ifEmpty { "/" }
            val guest = parts.getOrElse(1) { parts[0] }.trimEnd('/').ifEmpty { "/" }
            if (host == root && guest == root) continue
            require(guest != "/") { "direct engine: root-overriding bind is unsupported" }
            found[guest] = Mount(host, guest)
        }
        return found.values.sortedByDescending { it.guest.length }
    }

    internal fun webArguments(command: String): List<String> {
        val prefix = "echo \$\$ > /tmp/dsh-web.pid; exec /usr/local/bin/dsh "
        require(command.startsWith(prefix)) { "direct engine: unsupported launch template" }
        val text = command.removePrefix(prefix)
        require(Regex("[A-Za-z0-9_./ :\\-]+").matches(text)) { "direct engine: unsupported launch syntax" }
        val args = text.trim().split(Regex(" +"))
        require(args.firstOrNull() == "web") { "direct engine: only the web profile can run directly" }
        var i = 1
        var port = false
        var host = false
        while (i < args.size) {
            when (args[i]) {
                "--no-open" -> i++
                "--patch" -> {
                    require(i + 1 < args.size && args[i + 1].startsWith('/')) { "direct engine: invalid patch argument" }
                    i += 2
                }
                "--host" -> {
                    require(!host && args.getOrNull(i + 1) == "127.0.0.1") { "direct engine: loopback host required" }
                    host = true
                    i += 2
                }
                "--port" -> {
                    require(!port && args.getOrNull(i + 1)?.toIntOrNull() in 0..65535) { "direct engine: invalid port" }
                    port = true
                    i += 2
                }
                else -> throw IllegalArgumentException("direct engine: unsupported web flag ${args[i]}")
            }
        }
        require(port && host) { "direct engine: host and port required" }
        return args
    }

    private fun libraryDirectories(abi: String): List<String> {
        loaderPath(abi)
        val triplet = if (abi == "x86_64") "x86_64-linux-gnu" else "aarch64-linux-gnu"
        val arch = if (abi == "x86_64") "x64" else "arm64"
        return listOf(
            "usr/lib/$triplet",
            "lib/$triplet",
            "usr/lib",
            "lib",
            "opt/dsh/node_modules/@img/sharp-libvips-linux-$arch/lib",
            "opt/dsh/node_modules/sherpa-onnx-linux-$arch",
        )
    }

    internal fun prepareDirect(
        rootfs: File,
        abi: String,
        argv: List<String>,
        hostEnv: Map<String, String>,
        port: Int,
        hostShell: String = "/system/bin/sh",
        runtimeVersion: String = "",
        nativeLibraryDir: String = "",
        skipAvailabilityCheck: Boolean = false,
    ): LaunchPlan {
        val root = rootfs.canonicalFile
        val rootPath = root.path
        val envAt = argv.indexOf("/usr/bin/env")
        require(envAt > 0 && argv.getOrNull(envAt + 1) == "-i") { "direct engine: missing guest environment" }

        val guest = linkedMapOf<String, String>()
        var i = envAt + 2
        while (i < argv.size && argv[i].contains('=')) {
            val pair = argv[i++].split('=', limit = 2)
            require(Regex("[A-Za-z_][A-Za-z0-9_]*").matches(pair[0])) { "direct engine: invalid environment name" }
            guest[pair[0]] = pair[1]
        }
        require(argv.drop(i).take(2) == listOf("/bin/sh", "-c") && argv.size == i + 3) {
            "direct engine: unsupported guest command"
        }
        val web = webArguments(argv.last()).toMutableList()
        for (at in 1 until web.lastIndex) {
            if (web[at] == "--patch") web[at + 1] = rootPath + web[at + 1]
        }

        val guestPath = guest["PATH"] ?: "/usr/local/bin:/usr/bin:/bin"
        val proot = argv.take(envAt).filterNot { it.startsWith("--cwd=") }.toMutableList()
        val sameBind = samePathBind(root)
        if (!proot.contains(sameBind)) proot.addAll(listOf("-b", sameBind))
        val prootEnvFingerprint = listOf("LD_LIBRARY_PATH", "PROOT_LOADER", "PROOT_TMP_DIR", "PROOT_L2S_DIR")
            .map { key -> key to hostEnv[key] }
        val cacheKey = DirectPreparedKey(
            runtimeVersion = runtimeVersion,
            rootPath = rootPath,
            nativeLibraryDir = nativeLibraryDir,
            abi = abi,
            hostShell = hostShell,
            guestPath = guestPath,
            prootArgv = proot.toList(),
            prootHostEnv = prootEnvFingerprint,
        )

        val cached = cachedDirect?.takeIf { it.key == cacheKey && hasGeneratedConfig(root) }
        val expectedFingerprint = if (cached == null) directPreparedFingerprint(cacheKey) else null
        val diskHit = cached == null && expectedFingerprint != null && hasMatchingPreparedFingerprint(root, expectedFingerprint)
        val mounts: List<Mount>
        val bin: String
        val loader: String
        val libraries: String
        val node: String
        val preload: String

        if (cached != null) {
            if (!skipAvailabilityCheck) {
                check(directCompatibilityReason(root) == null) { "direct engine: proot hard-link store incompatible" }
            }
            mounts = cached.mounts
            bin = cached.bin
            loader = cached.loader
            libraries = cached.libraries
            node = cached.node
            preload = cached.preload
        } else if (diskHit) {
            if (!skipAvailabilityCheck) {
                check(directCompatibilityReason(root) == null) { "direct engine: proot hard-link store incompatible" }
            }
            loader = File(root, loaderPath(abi)).path
            libraries = libraryDirectories(abi).joinToString(":") { File(root, it).path }
            node = File(root, "opt/node/bin/node").path
            preload = File(root, DIRECT_PRELOAD).path
            bin = File(root, "$DIRECT_OWNED/bin").path
            mounts = parseMounts(proot, rootPath)
            cachedDirect = DirectPreparedCache(
                key = cacheKey,
                mounts = mounts,
                bin = bin,
                loader = loader,
                libraries = libraries,
                node = node,
                preload = preload,
            )
        } else {
            if (!skipAvailabilityCheck) {
                val unavailable = directUnavailable(root, abi)
                check(unavailable == null) { "direct engine: $unavailable" }
                check(directCompatibilityReason(root) == null) { "direct engine: proot hard-link store incompatible" }
            }
            loader = File(root, loaderPath(abi)).path
            libraries = libraryDirectories(abi).joinToString(":") { File(root, it).path }
            node = File(root, "opt/node/bin/node").path
            preload = File(root, DIRECT_PRELOAD).path
            val owned = File(root, DIRECT_OWNED)
            for (relative in listOf("opt", "opt/dsh-app", DIRECT_OWNED, "$DIRECT_OWNED/bin")) {
                val dir = File(root, relative)
                require(!Files.isSymbolicLink(dir.toPath())) { "direct engine: generated directory is a symlink" }
                check(dir.isDirectory || dir.mkdir()) { "direct engine: cannot create $relative" }
            }
            bin = File(owned, "bin").path
            mounts = parseMounts(proot, rootPath)

            val guestWrapper = buildString {
                append("#!$hostShell\nset -e\n")
                append("unset DSH_GO_DIRECT_MAIN DSH_GO_DIRECT_ROOTFS LD_PRELOAD\n")
                append("export DSH_GO_RUNTIME_ROOT=${quote(rootPath)}\n")
                append("guest_path=${quote(guestPath)}\n")
                append("if [ \"\${DSH_GO_GUEST_PATH+x}\" = x ]; then guest_path=\"\$DSH_GO_GUEST_PATH\"; fi\n")
                for ((key, value) in prootEnvFingerprint) {
                    value?.let { append("export $key=${quote(it)}\n") }
                }
                append("exec ")
                append(proot.joinToString(" ", transform = ::quote))
                append(" --cwd=\"\$(pwd -P)\" /usr/bin/env -u LD_LIBRARY_PATH -u LD_PRELOAD -u PROOT_LOADER -u PROOT_TMP_DIR -u PROOT_L2S_DIR -u DSH_GO_GUEST_PATH ")
                append("\"PATH=\$guest_path\"")
                append(" 'SHELL=/bin/bash' 'TMPDIR=/tmp' \"\$@\"\n")
            }
            writeAtomic(File(bin, "guest"), guestWrapper, executable = true)
            for (shell in listOf("sh", "bash")) {
                writeAtomic(
                    File(bin, shell),
                    "#!$hostShell\nexec ${quote("$bin/guest")} ${quote("/bin/$shell")} \"\$@\"\n",
                    executable = true,
                )
            }
            val nodeScript = "#!$hostShell\nunset DSH_GO_DIRECT_MAIN\n" +
                "if [ -z \"\${HOME:-}\" ]; then export HOME=${quote("$rootPath/root")}; fi\n" +
                "if [ -z \"\${TMPDIR:-}\" ]; then export TMPDIR=${quote("$rootPath/tmp")}; fi\n" +
                "export DSH_GO_RUNTIME_ROOT=${quote(rootPath)} DSH_GO_DIRECT_ROOTFS=${quote(rootPath)}\n" +
                "exec ${quote(loader)} --library-path ${quote(libraries)} ${quote(node)} ${quote("--import=$preload")} \"\$@\"\n"
            writeAtomic(File(bin, "node"), nodeScript, executable = true)
            for (name in listOf("pnpm", "pnpx")) {
                writeAtomic(
                    File(bin, name),
                    "#!$hostShell\nexport pnpm_config_package_import_method=copy npm_config_package_import_method=copy\n" +
                        "exec ${quote("$bin/node")} ${quote("$rootPath/usr/local/lib/node_modules/pnpm/bin/$name.mjs")} \"\$@\"\n",
                    executable = true,
                )
            }

            val rgArch = if (abi == "x86_64") "x64" else "arm64"
            val rg = File(root, "opt/dsh/node_modules/@vscode/ripgrep-linux-$rgArch/bin/rg")
            require(rg.isFile) { "direct engine: packaged ripgrep missing" }
            val dynamic = elfHasInterpreter(rg)
            val values = linkedMapOf(
                "rootfs" to rootPath,
                "bin" to bin,
                "loader" to loader,
                "libraryPath" to libraries,
                "node" to node,
                "hostShell" to hostShell,
            )
            val config = "{\"schema\":2," +
                values.entries.joinToString(",") { jsonString(it.key) + ":" + jsonString(it.value) } +
                ",\"mounts\":[" +
                mounts.joinToString(",") { "{\"host\":" + jsonString(it.host) + ",\"guest\":" + jsonString(it.guest) + "}" } +
                "],\"ripgrep\":{\"path\":" + jsonString(rg.path) + ",\"dynamic\":$dynamic}}\n"
            writeAtomic(File(owned, "config.json"), config)
            preservePhysicalAlias(root)
            writeAtomic(File(owned, PREPARED_FINGERPRINT_FILE), expectedFingerprint ?: directPreparedFingerprint(cacheKey))

            cachedDirect = DirectPreparedCache(
                key = cacheKey,
                mounts = mounts,
                bin = bin,
                loader = loader,
                libraries = libraries,
                node = node,
                preload = preload,
            )
        }

        val directEnv = LinkedHashMap(hostEnv)
        directEnv.keys.removeAll { it.startsWith("PROOT_") || it == "LD_LIBRARY_PATH" || it == "LD_PRELOAD" }
        directEnv.putAll(guest)
        fun hostPath(path: String): String {
            if (!path.startsWith('/') || path == rootPath || path.startsWith("$rootPath/")) return path
            val mount = mounts.firstOrNull { path == it.guest || path.startsWith("${it.guest}/") }
            return if (mount == null) rootPath + path else mount.host + path.removePrefix(mount.guest)
        }
        for (key in listOf(
            "HOME",
            "DSH_HOME",
            "DSH_AGENTS_HOME",
            "TMPDIR",
            "NODE_EXTRA_CA_CERTS",
            "SSL_CERT_FILE",
            "NODE_COMPILE_CACHE",
        )) {
            directEnv[key]?.let { value ->
                if (value.isNotEmpty()) directEnv[key] = hostPath(value)
            }
        }
        directEnv["NODE_COMPILE_CACHE"]?.takeIf { it.isNotBlank() }?.let { cachePath ->
            runCatching { File(cachePath).mkdirs() }
        }
        directEnv["SSL_CERT_DIR"]?.let { directEnv["SSL_CERT_DIR"] = it.split(':').joinToString(":", transform = ::hostPath) }
        directEnv["HOME"] = directEnv["HOME"] ?: "$rootPath/root"
        directEnv["DSH_HOME"] = directEnv["DSH_HOME"] ?: "$rootPath/root/.dsh"
        directEnv["TMPDIR"] = directEnv["TMPDIR"] ?: "$rootPath/tmp"
        directEnv["SHELL"] = "$bin/bash"
        directEnv["PATH"] = bin + ":" + guestPath.split(':').joinToString(":", transform = ::hostPath)
        directEnv["TZDIR"] = "$rootPath/usr/share/zoneinfo"
        directEnv["DSH_GO_RUNTIME_ROOT"] = rootPath
        directEnv["DSH_GO_DIRECT_ROOTFS"] = rootPath
        directEnv["DSH_GO_DIRECT_MAIN"] = "1"

        val launchArgv = listOf(
            loader,
            "--library-path",
            libraries,
            node,
            "--import=$preload",
            "$rootPath/opt/dsh/node_modules/@deepseek-ai/dsh/lib/bin.js",
        ) + web
        return LaunchPlan(
            method = LaunchMethod.DIRECT,
            argv = launchArgv,
            environment = directEnv,
            cwd = File(root, "root"),
            port = port,
        )
    }

    private fun prepareTawcroot(
        rootfs: String,
        nativeLibraryDir: String,
        prootArgv: List<String>,
        hostEnvironment: Map<String, String>,
        port: Int,
    ): LaunchPlan {
        if (!validAbsolutePath(rootfs) || rootfs.lastIndexOf('/') == 0 || !validAbsolutePath(nativeLibraryDir)) {
            throw TawcrootUnsupported("path")
        }
        val prefix = listOf(
            "$nativeLibraryDir/libproot.so", "--kill-on-exit", "--link2symlink",
            "--sysvipc", "-L", "-0", "--rootfs=$rootfs", "--cwd=/root",
        )
        if (prootArgv.take(prefix.size) != prefix) throw TawcrootUnsupported("prefix")
        val envAt = prootArgv.indexOf("/usr/bin/env")
        if (envAt < prefix.size || prootArgv.getOrNull(envAt + 1) != "-i" || envAt + 2 >= prootArgv.size) {
            throw TawcrootUnsupported("command")
        }

        val runtimeDir = rootfs.substringBeforeLast('/')
        val view = TawcrootDevView(
            "$runtimeDir/dev-view",
            linkedMapOf<String, String>().apply {
                TAWC_DEVICES.filter { File("/dev", it).exists() }.forEach { put(it, "/dev/$it") }
                put("random", "/dev/urandom")
                put("fd", "/proc/self/fd")
                put("stdin", "/proc/self/fd/0")
                put("stdout", "/proc/self/fd/1")
                put("stderr", "/proc/self/fd/2")
            },
        )
        val fixed = linkedMapOf<String, String?>(
            "/dev" to "${view.directory}:/dev",
            "/dev/urandom:/dev/random" to null,
            "/proc" to "/proc:/proc",
            "/proc/self/fd:/dev/fd" to null,
            "/proc/self/fd/0:/dev/stdin" to null,
            "/proc/self/fd/1:/dev/stdout" to null,
            "/proc/self/fd/2:/dev/stderr" to null,
            "/sys" to "/sys:/sys",
            "$rootfs/var/lib/dsh-app/empty:/sys/fs/selinux" to "$rootfs/var/lib/dsh-app/empty:/sys/fs/selinux",
            "$rootfs/var/lib/dsh-app/shm:/dev/shm" to "$rootfs/var/lib/dsh-app/shm:/dev/shm",
            "/system" to "/system:/system",
            "/apex" to "/apex:/apex",
        )
        val remaining = fixed.keys.toMutableSet()
        val guests = mutableSetOf<String>()
        val argv = mutableListOf("$nativeLibraryDir/$TAWCROOT_LIBRARY", "-s", "-r", rootfs)
        var at = prefix.size
        while (at < envAt) {
            if (prootArgv[at] != "-b" || at + 1 >= envAt) throw TawcrootUnsupported("bind")
            val value = prootArgv[at + 1]
            if (fixed.containsKey(value)) {
                if (!remaining.remove(value)) throw TawcrootUnsupported("bind")
                fixed[value]?.let { argv += listOf("-b", it) }
            } else {
                val parts = value.split(':')
                if (parts.size !in 1..2 || parts.any { !validAbsolutePath(it) }) throw TawcrootUnsupported("bind")
                val host = parts[0]
                val guest = parts.getOrElse(1) { host }
                val alias = host == rootfs && guest == rootfs
                if (!alias) throw TawcrootUnsupported("bind")
                if (!guests.add(guest)) throw TawcrootUnsupported("bind")
                argv += listOf("-b", "$host:$guest")
            }
            at += 2
        }
        if (remaining.isNotEmpty()) throw TawcrootUnsupported("bind")
        argv += "--"
        argv += prootArgv.drop(envAt)
        val environment = hostEnvironment.filterKeys { !it.startsWith("PROOT_") && it != "LD_LIBRARY_PATH" }
        return LaunchPlan(
            method = LaunchMethod.TAWCROOT,
            argv = argv,
            environment = environment,
            cwd = File("$rootfs/root"),
            port = port,
            devView = view,
        )
    }

    private fun writeDevView(view: TawcrootDevView) {
        val dir = File(view.directory)
        check(!Files.isSymbolicLink(dir.toPath()) && (dir.isDirectory || dir.mkdirs())) {
            "tawcroot: cannot create ${dir.name}"
        }
        for ((name, target) in view.links) {
            val link = File(dir, name).toPath()
            Files.deleteIfExists(link)
            Files.createSymbolicLink(link, File(target).toPath())
        }
    }

    private fun tawcrootStoreOf(rootfs: File): File = File(rootfs.canonicalFile.parentFile, "tawcroot")

    fun tawcrootLinksPending(rootfs: File): Boolean = try {
        val store = tawcrootStoreOf(rootfs).toPath()
        val dir = store.resolve("link")
        Files.exists(store.resolve("intent"), LinkOption.NOFOLLOW_LINKS) ||
            (Files.isDirectory(dir, LinkOption.NOFOLLOW_LINKS) &&
                Files.newDirectoryStream(dir).use { it.iterator().hasNext() })
    } catch (_: Exception) {
        false
    }

    /** Converts tawcroot emulated hard links back to real files before PRoot/Direct starts. */
    fun untangleTawcrootLinks(rootfs: File, onLog: (String) -> Unit = {}) {
        if (!tawcrootLinksPending(rootfs)) return
        val root = rootfs.canonicalFile.toPath()
        val store = tawcrootStoreOf(rootfs).toPath()
        val objects = store.resolve("link")
        val random = SecureRandom()

        recoverTawcrootNewNames(root, store, objects, onLog)

        val names = ArrayList<Pair<Path, Path>>()
        var incomplete = false
        Files.walkFileTree(
            root,
            object : SimpleFileVisitor<Path>() {
                override fun visitFileFailed(file: Path, exc: IOException): FileVisitResult {
                    if (file.parent != root || file.fileName.toString() !in TAWC_MOUNT_POINTS) {
                        incomplete = true
                    }
                    return FileVisitResult.CONTINUE
                }

                override fun visitFile(file: Path, attrs: BasicFileAttributes): FileVisitResult {
                    if (attrs.isSymbolicLink) {
                        val target = Files.readSymbolicLink(file).toString()
                        if (target.startsWith(TAWC_LINK_PREFIX)) {
                            val token = target.removePrefix(TAWC_LINK_PREFIX)
                            val obj = objects.resolve(token)
                            if (TAWC_TOKEN.matches(token) && Files.exists(obj, LinkOption.NOFOLLOW_LINKS)) {
                                names += file to obj
                            } else {
                                incomplete = true
                            }
                        }
                    } else if (attrs.isRegularFile && TAWC_TEMP.matches(file.fileName.toString())) {
                        Files.deleteIfExists(file)
                    }
                    return FileVisitResult.CONTINUE
                }
            },
        )

        for (batch in names.sortedBy { it.first }.chunked(TAWC_BATCH_SIZE)) {
            val copies = ArrayList<Pair<Path, Path>>()
            try {
                for ((name, obj) in batch) {
                    val temp = name.resolveSibling(TAWC_TEMP_PREFIX + "%016x".format(random.nextLong()) + ".tmp")
                    if (Files.isSymbolicLink(obj)) {
                        Files.createSymbolicLink(temp, Files.readSymbolicLink(obj))
                    } else {
                        Files.copy(obj, temp, StandardCopyOption.COPY_ATTRIBUTES, LinkOption.NOFOLLOW_LINKS)
                    }
                    copies += temp to name
                }
                for ((temp, name) in copies) {
                    Files.move(temp, name, StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE)
                }
            } finally {
                for ((temp, _) in copies) runCatching { Files.deleteIfExists(temp) }
            }
        }
        if (!incomplete) {
            FeatherRuntimeDownloader.deleteRecursivelySafely(store.toFile())
        }
    }

    private fun recoverTawcrootNewNames(
        root: Path,
        store: Path,
        objects: Path,
        onLog: (String) -> Unit,
    ) {
        val intentPath = store.resolve("intent")
        if (Files.isSymbolicLink(intentPath)) {
            onLog("[feather] warning: removing symlinked tawcroot intent file")
            runCatching { Files.deleteIfExists(intentPath) }
            return
        }
        val input = try {
            Files.newInputStream(intentPath)
        } catch (_: NoSuchFileException) {
            return
        }
        val parsed = try {
            DataInputStream(input).use { stream ->
                val header = ByteBuffer.allocate(32).order(ByteOrder.LITTLE_ENDIAN)
                stream.readFully(header.array())
                if (header.getInt(0) != 0x494c5754 || header.getInt(4) != 3) {
                    onLog("[feather] warning: ignoring corrupt tawcroot intent header; cleaning up")
                    null
                } else {
                    val tokenSize = header.getInt(16)
                    val sourceSize = header.getInt(20)
                    val destSize = header.getInt(24)
                    if (tokenSize !in 1..31 || sourceSize !in 0..4095 || destSize !in 0..4095) {
                        onLog("[feather] warning: ignoring invalid tawcroot intent sizes; cleaning up")
                        null
                    } else {
                        fun text(size: Int) = ByteArray(size).also { stream.readFully(it) }.toString(Charsets.UTF_8)
                        val tok = text(tokenSize)
                        if (!TAWC_TOKEN.matches(tok)) {
                            onLog("[feather] warning: ignoring invalid tawcroot intent token; cleaning up")
                            null
                        } else {
                            Triple(tok, text(sourceSize), text(destSize))
                        }
                    }
                }
            }
        } catch (e: EOFException) {
            onLog("[feather] warning: ignoring truncated tawcroot intent file (${e.message ?: "EOF"}); cleaning up")
            null
        } catch (e: IOException) {
            onLog("[feather] warning: ignoring unreadable tawcroot intent file (${e.message ?: e.javaClass.simpleName}); cleaning up")
            null
        }
        if (parsed == null) {
            runCatching { Files.deleteIfExists(intentPath) }
            return
        }
        val (token, source, destination) = parsed
        val objectPresent = Files.exists(objects.resolve(token), LinkOption.NOFOLLOW_LINKS)
        val work = store.resolve("work")
        val staged = listOf(work.resolve("$token.dst") to destination, work.resolve("$token.src") to source)

        fun matchesToken(path: Path): Boolean = try {
            Files.readSymbolicLink(path).toString() == TAWC_LINK_PREFIX + token
        } catch (_: NoSuchFileException) {
            false
        } catch (_: NotLinkException) {
            false
        }

        fun recoveryPath(recorded: String): Path? {
            if (recorded.isEmpty()) return null
            val path = try {
                root.fileSystem.getPath(recorded)
            } catch (_: InvalidPathException) {
                return null
            }
            if (!path.isAbsolute || !path.normalize().startsWith(root) || path == root) return null
            val parent = try {
                path.parent.toRealPath()
            } catch (_: NoSuchFileException) {
                return null
            }
            if (!parent.startsWith(root)) return null
            return parent.resolve(path.fileName)
        }

        if (objectPresent) {
            for ((entry, recorded) in staged) {
                if (!matchesToken(entry)) continue
                val name = recoveryPath(recorded) ?: continue
                try {
                    Files.move(entry, name)
                } catch (_: FileAlreadyExistsException) {
                } catch (_: NoSuchFileException) {
                }
            }
        } else {
            for ((entry, _) in staged) {
                if (matchesToken(entry)) Files.deleteIfExists(entry)
            }
            recoveryPath(destination)?.let { if (matchesToken(it)) Files.deleteIfExists(it) }
        }
    }

    /** Reclaims stale `proot-<pid>-XXXXXX` glue directories left behind by exited tracers. */
    fun pruneProotTempFiles(directory: File, isProcessGone: (Int) -> Boolean): Int {
        var removed = 0
        try {
            val path = directory.toPath()
            val parent = path.parent ?: return 0
            val expectedParent = Files.readAttributes(parent, BasicFileAttributes::class.java, LinkOption.NOFOLLOW_LINKS)
            if (!expectedParent.isDirectory) return 0
            Files.newDirectoryStream(parent).use { opened ->
                val cache = opened as? SecureDirectoryStream<Path> ?: return 0
                if (!sameDirectory(expectedParent, cache.dirAttributes())) return 0
                cache.newDirectoryStream(path.fileName, LinkOption.NOFOLLOW_LINKS).use { temp ->
                    for (entry in temp) {
                        val name = entry.fileName
                        val pid = PROOT_TMP_NAME.matchEntire(name.toString())?.groupValues?.get(1)?.toIntOrNull()
                            ?: continue
                        try {
                            val expected = temp.dirAttributes(name)
                            if (!expected.isDirectory || expected.fileKey() == null) continue
                            val emptied = temp.newDirectoryStream(name, LinkOption.NOFOLLOW_LINKS).use { child ->
                                if (!sameDirectory(expected, child.dirAttributes()) ||
                                    !runCatching { isProcessGone(pid) }.getOrDefault(false) ||
                                    !sameDirectory(expected, temp.dirAttributes(name))
                                ) {
                                    false
                                } else {
                                    clearSecureDir(child)
                                    true
                                }
                            }
                            if (emptied && sameDirectory(expected, temp.dirAttributes(name))) {
                                temp.deleteDirectory(name)
                                removed++
                            }
                        } catch (_: Exception) {
                        }
                    }
                }
            }
        } catch (_: NoSuchFileException) {
        } catch (_: IOException) {
        } catch (_: SecurityException) {
        } catch (_: UnsupportedOperationException) {
        } catch (_: DirectoryIteratorException) {
        }
        return removed
    }

    private fun sameDirectory(expected: BasicFileAttributes, actual: BasicFileAttributes): Boolean =
        expected.isDirectory && actual.isDirectory && expected.fileKey() != null && expected.fileKey() == actual.fileKey()

    private fun SecureDirectoryStream<Path>.dirAttributes(name: Path? = null): BasicFileAttributes =
        (if (name == null) {
            getFileAttributeView(BasicFileAttributeView::class.java)
        } else {
            getFileAttributeView(name, BasicFileAttributeView::class.java, LinkOption.NOFOLLOW_LINKS)
        }).readAttributes()

    private fun clearSecureDir(directory: SecureDirectoryStream<Path>) {
        for (entry in directory) {
            val name = entry.fileName
            val expected = directory.dirAttributes(name)
            if (expected.isDirectory) {
                directory.newDirectoryStream(name, LinkOption.NOFOLLOW_LINKS).use { child ->
                    if (!sameDirectory(expected, child.dirAttributes())) throw IOException("temp dir changed")
                    clearSecureDir(child)
                }
                if (!sameDirectory(expected, directory.dirAttributes(name))) throw IOException("temp dir changed")
                directory.deleteDirectory(name)
            } else {
                directory.deleteFile(name)
            }
        }
    }

    internal fun elfHasInterpreter(file: File): Boolean {
        RandomAccessFile(file, "r").use { input ->
            val header = ByteArray(64).also(input::readFully)
            require(
                header.sliceArray(0..3).contentEquals(byteArrayOf(0x7f, 69, 76, 70)) &&
                    header[4] == 2.toByte() &&
                    header[5] == 1.toByte(),
            ) { "direct engine: unsupported ELF" }
            fun number(bytes: ByteArray, at: Int, count: Int): Long =
                (0 until count).fold(0L) { n, shift -> n or ((bytes[at + shift].toLong() and 255L) shl (shift * 8)) }
            val offset = number(header, 32, 8)
            val size = number(header, 54, 2).toInt()
            val count = number(header, 56, 2).toInt()
            require(offset >= 64L && size in 56..256 && count in 1..1024) {
                "direct engine: invalid ELF program headers"
            }
            input.seek(offset)
            repeat(count) {
                val entry = ByteArray(size).also(input::readFully)
                if (number(entry, 0, 4) == 3L) return true
            }
            return false
        }
    }

    private fun validAbsolutePath(value: String): Boolean =
        value.startsWith('/') && value != "/" &&
            value.none { it == ':' || it == '\n' || it == '\u0000' } &&
            value.substring(1).split('/').all { it.isNotEmpty() && it != "." && it != ".." }

    private fun quote(value: String): String {
        require('\u0000' !in value && '\n' !in value && '\r' !in value) { "direct engine: invalid shell argument" }
        return "'" + value.replace("'", "'\\''") + "'"
    }

    private fun writeAtomic(file: File, text: String, executable: Boolean = false) {
        val bytes = text.toByteArray(Charsets.UTF_8)
        if (Files.isRegularFile(file.toPath(), LinkOption.NOFOLLOW_LINKS) &&
            runCatching { file.readBytes().contentEquals(bytes) }.getOrDefault(false)
        ) {
            if (executable && !file.canExecute()) {
                check(file.setExecutable(true, true))
            }
            return
        }
        val temp = File.createTempFile(".feather-direct-", ".tmp", file.parentFile)
        try {
            temp.writeBytes(bytes)
            temp.setReadable(false, false)
            temp.setWritable(false, false)
            check(temp.setReadable(true, true) && temp.setWritable(true, true))
            if (executable) check(temp.setExecutable(true, true))
            Files.move(
                temp.toPath(),
                file.toPath(),
                StandardCopyOption.REPLACE_EXISTING,
                StandardCopyOption.ATOMIC_MOVE,
            )
        } finally {
            temp.delete()
        }
    }

    private fun jsonString(value: String): String = buildString {
        append('"')
        for (c in value) {
            when (c) {
                '"' -> append("\\\"")
                '\\' -> append("\\\\")
                in '\u0000'..'\u001f' -> append("\\u" + c.code.toString(16).padStart(4, '0'))
                else -> append(c)
            }
        }
        append('"')
    }
}
