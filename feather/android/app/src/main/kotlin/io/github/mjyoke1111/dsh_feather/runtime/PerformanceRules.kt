package io.github.mjyoke1111.dsh_feather.runtime

/**
 * Pure JVM memory and thread-pool policy for the on-device Node.js DSH process.
 *
 * Caps V8 old-space heap aggressively on mobile hardware so Flutter, Android,
 * and spawned tools avoid LMKD kills:
 * - <= 4 GiB RAM (or Android low-RAM device): 256 MiB
 * - <= 6 GiB RAM (or unknown RAM): 384 MiB
 * - > 6 GiB RAM: 512 MiB
 */
object PerformanceRules {
    const val MIB = 1024L * 1024L
    const val GIB = 1024L * MIB
    const val LOW_RAM_BYTES = 4L * GIB
    const val MEDIUM_RAM_BYTES = 6L * GIB

    const val HEAP_CAP_LOW_MB = 256
    const val HEAP_CAP_MEDIUM_MB = 384
    const val HEAP_CAP_HIGH_MB = 512
    const val UV_THREADPOOL_SIZE_LOW = 1
    const val UV_THREADPOOL_SIZE = 2
    const val UV_THREADPOOL_SIZE_HIGH = 4
    const val DEFAULT_NODE_COMPILE_CACHE = "/root/.cache/node-compile-cache"

    private val ENV_NAME = Regex("[A-Za-z_][A-Za-z0-9_]*")
    private val HEAP_LIMIT = Regex(
        "(?:^|[\\s\"'])--(?:max[-_]old[-_]space[-_]size(?:[-_]percentage)?|max[-_]heap[-_]size)(?:[=\\s\"']|$)",
    )
    private val OPTIMIZE_FOR_SIZE = Regex("(?:^|[\\s\"'])--optimize[-_]for[-_]size(?:[\\s\"']|$)")

    fun v8HeapCapMb(totalMemoryBytes: Long?, lowRam: Boolean = false): Int = when {
        lowRam -> HEAP_CAP_LOW_MB
        totalMemoryBytes == null || totalMemoryBytes <= 0L -> HEAP_CAP_MEDIUM_MB
        totalMemoryBytes <= LOW_RAM_BYTES -> HEAP_CAP_LOW_MB
        totalMemoryBytes <= MEDIUM_RAM_BYTES -> HEAP_CAP_MEDIUM_MB
        else -> HEAP_CAP_HIGH_MB
    }

    fun shouldOptimizeForSize(totalMemoryBytes: Long?, lowRam: Boolean = false): Boolean =
        lowRam || totalMemoryBytes == null || totalMemoryBytes <= 0L || totalMemoryBytes <= MEDIUM_RAM_BYTES

    fun uvThreadpoolSize(
        totalMemoryBytes: Long?,
        lowRam: Boolean = false,
        cpuCount: Int = Runtime.getRuntime().availableProcessors(),
    ): Int = when {
        cpuCount <= 1 -> UV_THREADPOOL_SIZE_LOW
        !lowRam && totalMemoryBytes != null && totalMemoryBytes > MEDIUM_RAM_BYTES && cpuCount >= 4 ->
            UV_THREADPOOL_SIZE_HIGH
        else -> UV_THREADPOOL_SIZE
    }

    fun nodeOptions(
        totalMemoryBytes: Long?,
        lowRam: Boolean = false,
        existing: String? = null,
    ): String {
        val trimmed = existing.orEmpty().trim()
        val capMb = v8HeapCapMb(totalMemoryBytes, lowRam)
        val optimizeForSize = shouldOptimizeForSize(totalMemoryBytes, lowRam)
        return buildList {
            if (trimmed.isNotEmpty()) add(trimmed)
            if (!HEAP_LIMIT.containsMatchIn(trimmed)) add("--max-old-space-size=$capMb")
            if (optimizeForSize && !OPTIMIZE_FOR_SIZE.containsMatchIn(trimmed)) add("--optimize-for-size")
        }.joinToString(" ")
    }

    /** Extract static `KEY=VALUE` assignments that appear after `/usr/bin/env` in `launch.argv`. */
    fun manifestEnvironment(
        argv: List<String>,
        hostEnv: Map<String, String> = emptyMap(),
    ): Map<String, String> {
        val out = LinkedHashMap(hostEnv)
        val start = argv.indexOf("/usr/bin/env")
        if (start < 0) return out
        for (arg in argv.drop(start + 1)) {
            if (arg == "{GUEST_ENV}") break
            if (arg == "-i" || arg == "--ignore-environment") continue
            val split = arg.indexOf('=')
            if (split <= 0 || !ENV_NAME.matches(arg.substring(0, split))) break
            out[arg.substring(0, split)] = arg.substring(split + 1)
        }
        return out
    }

    /**
     * Composes guest `NODE_OPTIONS`, `UV_THREADPOOL_SIZE`, and `NODE_COMPILE_CACHE`
     * while preserving manifest defaults (e.g. `--dns-result-order=ipv4first`)
     * and respecting explicit caller overrides.
     */
    fun engineEnvironment(
        totalMemoryBytes: Long?,
        lowRam: Boolean = false,
        manifestDefaults: Map<String, String> = emptyMap(),
        explicit: Map<String, String> = emptyMap(),
        cpuCount: Int = Runtime.getRuntime().availableProcessors(),
    ): Map<String, String> = LinkedHashMap(explicit).apply {
        if (!containsKey("NODE_OPTIONS")) {
            put("NODE_OPTIONS", nodeOptions(totalMemoryBytes, lowRam, manifestDefaults["NODE_OPTIONS"]))
        }
        if (!containsKey("UV_THREADPOOL_SIZE")) {
            put(
                "UV_THREADPOOL_SIZE",
                manifestDefaults["UV_THREADPOOL_SIZE"] ?: uvThreadpoolSize(totalMemoryBytes, lowRam, cpuCount).toString(),
            )
        }
        if (!containsKey("NODE_COMPILE_CACHE")) {
            put(
                "NODE_COMPILE_CACHE",
                manifestDefaults["NODE_COMPILE_CACHE"] ?: DEFAULT_NODE_COMPILE_CACHE,
            )
        }
    }
}
