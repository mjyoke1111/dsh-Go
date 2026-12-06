package io.github.mjyoke1111.dsh_feather.runtime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PerformanceRulesTest {

    @Test
    fun heapCapBoundariesMatchDeviceRamTiers() {
        val gib = PerformanceRules.GIB
        assertEquals(384, PerformanceRules.v8HeapCapMb(null))
        assertEquals(384, PerformanceRules.v8HeapCapMb(0L))
        assertEquals(384, PerformanceRules.v8HeapCapMb(-1L))

        assertEquals(256, PerformanceRules.v8HeapCapMb(2L * gib))
        assertEquals(256, PerformanceRules.v8HeapCapMb(4L * gib))

        assertEquals(384, PerformanceRules.v8HeapCapMb(4L * gib + 1L))
        assertEquals(384, PerformanceRules.v8HeapCapMb(6L * gib))

        assertEquals(512, PerformanceRules.v8HeapCapMb(6L * gib + 1L))
        assertEquals(512, PerformanceRules.v8HeapCapMb(8L * gib))
        assertEquals(512, PerformanceRules.v8HeapCapMb(12L * gib))
        assertEquals(512, PerformanceRules.v8HeapCapMb(Long.MAX_VALUE))
    }

    @Test
    fun lowRamFlagAlwaysCapsHeapAt256MiB() {
        val gib = PerformanceRules.GIB
        assertEquals(256, PerformanceRules.v8HeapCapMb(null, lowRam = true))
        assertEquals(256, PerformanceRules.v8HeapCapMb(8L * gib, lowRam = true))
        assertEquals(256, PerformanceRules.v8HeapCapMb(16L * gib, lowRam = true))
    }

    @Test
    fun optimizeForSizeRestrictedToLowRamOrFourGiBAndBelow() {
        val gib = PerformanceRules.GIB
        assertTrue(PerformanceRules.shouldOptimizeForSize(null))
        assertTrue(PerformanceRules.shouldOptimizeForSize(0L))
        assertTrue(PerformanceRules.shouldOptimizeForSize(4L * gib))
        assertFalse(PerformanceRules.shouldOptimizeForSize(4L * gib + 1L))
        assertFalse(PerformanceRules.shouldOptimizeForSize(6L * gib))
        assertFalse(PerformanceRules.shouldOptimizeForSize(6L * gib + 1L))
        assertFalse(PerformanceRules.shouldOptimizeForSize(8L * gib))
        assertFalse(PerformanceRules.shouldOptimizeForSize(12L * gib))
        assertTrue(PerformanceRules.shouldOptimizeForSize(6L * gib, lowRam = true))
        assertTrue(PerformanceRules.shouldOptimizeForSize(8L * gib, lowRam = true))
        assertTrue(PerformanceRules.shouldOptimizeForSize(16L * gib, lowRam = true))
    }

    @Test
    fun nodeOptionsTunesOptimizeForSizeByRamTier() {
        val gib = PerformanceRules.GIB
        assertEquals(
            "--max-old-space-size=256 --optimize-for-size",
            PerformanceRules.nodeOptions(4L * gib),
        )
        assertEquals(
            "--max-old-space-size=384",
            PerformanceRules.nodeOptions(6L * gib),
        )
        assertEquals(
            "--max-old-space-size=512",
            PerformanceRules.nodeOptions(8L * gib),
        )
        assertEquals(
            "--max-old-space-size=512",
            PerformanceRules.nodeOptions(12L * gib),
        )
        assertEquals(
            "--max-old-space-size=256 --optimize-for-size",
            PerformanceRules.nodeOptions(8L * gib, lowRam = true),
        )
    }

    @Test
    fun nodeOptionsPreservesManifestFlagsWithoutDuplicating() {
        val gib = PerformanceRules.GIB
        assertEquals(
            "--dns-result-order=ipv4first --max-old-space-size=256 --optimize-for-size",
            PerformanceRules.nodeOptions(4L * gib, existing = "--dns-result-order=ipv4first"),
        )
        assertEquals(
            "--dns-result-order=ipv4first --max-old-space-size=384",
            PerformanceRules.nodeOptions(6L * gib, existing = "--dns-result-order=ipv4first"),
        )
        assertEquals(
            "--dns-result-order=ipv4first --max-old-space-size=512",
            PerformanceRules.nodeOptions(8L * gib, existing = "--dns-result-order=ipv4first"),
        )
        assertEquals(
            "--optimize-for-size --max-old-space-size=384",
            PerformanceRules.nodeOptions(6L * gib, existing = "--optimize-for-size"),
        )
        assertEquals(
            "--max-old-space-size=768 --optimize-for-size",
            PerformanceRules.nodeOptions(4L * gib, existing = "--max-old-space-size=768"),
        )
        assertEquals(
            "--max-old-space-size=768 --optimize-for-size",
            PerformanceRules.nodeOptions(4L * gib, existing = "--max-old-space-size=768 --optimize-for-size"),
        )
    }

    @Test
    fun uvThreadpoolSizeAdaptsToCpuAndRam() {
        val gib = PerformanceRules.GIB
        assertEquals(1, PerformanceRules.uvThreadpoolSize(8L * gib, lowRam = false, cpuCount = 1))
        assertEquals(1, PerformanceRules.uvThreadpoolSize(4L * gib, lowRam = false, cpuCount = 0))
        assertEquals(2, PerformanceRules.uvThreadpoolSize(8L * gib, lowRam = false, cpuCount = 2))
        assertEquals(2, PerformanceRules.uvThreadpoolSize(4L * gib, lowRam = false, cpuCount = 8))
        assertEquals(2, PerformanceRules.uvThreadpoolSize(6L * gib, lowRam = false, cpuCount = 8))
        assertEquals(2, PerformanceRules.uvThreadpoolSize(8L * gib, lowRam = true, cpuCount = 8))
        assertEquals(2, PerformanceRules.uvThreadpoolSize(null, lowRam = false, cpuCount = 8))
        assertEquals(4, PerformanceRules.uvThreadpoolSize(6L * gib + 1L, lowRam = false, cpuCount = 4))
        assertEquals(4, PerformanceRules.uvThreadpoolSize(8L * gib, lowRam = false, cpuCount = 8))
    }

    @Test
    fun engineEnvironmentSetsAdaptiveTuningAndRespectsOverrides() {
        val gib = PerformanceRules.GIB
        val defaults = PerformanceRules.manifestEnvironment(
            argv = listOf(
                "/lib/libproot.so",
                "/usr/bin/env",
                "-i",
                "HOME=/root",
                "NODE_OPTIONS=--dns-result-order=ipv4first",
                "{GUEST_ENV}",
                "/bin/sh",
                "-c",
                "NODE_OPTIONS=ignored",
            ),
            hostEnv = mapOf("TZ" to "UTC"),
        )
        val highRam = PerformanceRules.engineEnvironment(
            totalMemoryBytes = 8L * gib,
            lowRam = false,
            manifestDefaults = defaults,
            explicit = mapOf("TZ" to "Asia/Shanghai"),
            cpuCount = 8,
        )
        assertEquals(
            "--dns-result-order=ipv4first --max-old-space-size=512",
            highRam["NODE_OPTIONS"],
        )
        assertEquals("4", highRam["UV_THREADPOOL_SIZE"])
        assertEquals(PerformanceRules.DEFAULT_NODE_COMPILE_CACHE, highRam["NODE_COMPILE_CACHE"])
        assertEquals("Asia/Shanghai", highRam["TZ"])
        assertFalse(highRam.containsKey("HOME"))

        val singleCore = PerformanceRules.engineEnvironment(
            totalMemoryBytes = 8L * gib,
            lowRam = false,
            manifestDefaults = defaults,
            cpuCount = 1,
        )
        assertEquals("1", singleCore["UV_THREADPOOL_SIZE"])

        val midRam = PerformanceRules.engineEnvironment(
            totalMemoryBytes = 6L * gib,
            lowRam = false,
            manifestDefaults = defaults,
            cpuCount = 8,
        )
        assertEquals(
            "--dns-result-order=ipv4first --max-old-space-size=384",
            midRam["NODE_OPTIONS"],
        )
        assertEquals("2", midRam["UV_THREADPOOL_SIZE"])

        val overridden = PerformanceRules.engineEnvironment(
            totalMemoryBytes = 4L * gib,
            lowRam = true,
            manifestDefaults = defaults,
            explicit = mapOf(
                "NODE_OPTIONS" to "",
                "UV_THREADPOOL_SIZE" to "3",
                "NODE_COMPILE_CACHE" to "",
            ),
            cpuCount = 8,
        )
        assertEquals("", overridden["NODE_OPTIONS"])
        assertEquals("3", overridden["UV_THREADPOOL_SIZE"])
        assertEquals("", overridden["NODE_COMPILE_CACHE"])

        val manifestProvided = PerformanceRules.engineEnvironment(
            totalMemoryBytes = 8L * gib,
            lowRam = false,
            manifestDefaults = defaults + mapOf(
                "UV_THREADPOOL_SIZE" to "6",
                "NODE_COMPILE_CACHE" to "/tmp/custom-cache",
            ),
            cpuCount = 8,
        )
        assertEquals("6", manifestProvided["UV_THREADPOOL_SIZE"])
        assertEquals("/tmp/custom-cache", manifestProvided["NODE_COMPILE_CACHE"])
    }
}
