package io.github.mjyoke1111.dsh_feather.runtime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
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
    fun nodeOptionsIncludesHeapCapAndOptimizeForSize() {
        val gib = PerformanceRules.GIB
        assertEquals(
            "--max-old-space-size=256 --optimize-for-size",
            PerformanceRules.nodeOptions(4L * gib),
        )
        assertEquals(
            "--max-old-space-size=384 --optimize-for-size",
            PerformanceRules.nodeOptions(6L * gib),
        )
        assertEquals(
            "--max-old-space-size=512 --optimize-for-size",
            PerformanceRules.nodeOptions(8L * gib),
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
    fun engineEnvironmentSetsUvThreadpoolSizeAndRespectsExplicitOverrides() {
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
        val composed = PerformanceRules.engineEnvironment(
            totalMemoryBytes = 8L * gib,
            lowRam = false,
            manifestDefaults = defaults,
            explicit = mapOf("TZ" to "Asia/Shanghai"),
        )
        assertEquals(
            "--dns-result-order=ipv4first --max-old-space-size=512 --optimize-for-size",
            composed["NODE_OPTIONS"],
        )
        assertEquals("2", composed["UV_THREADPOOL_SIZE"])
        assertEquals("Asia/Shanghai", composed["TZ"])
        assertFalse(composed.containsKey("HOME"))

        val overridden = PerformanceRules.engineEnvironment(
            totalMemoryBytes = 4L * gib,
            lowRam = true,
            manifestDefaults = defaults,
            explicit = mapOf("NODE_OPTIONS" to "", "UV_THREADPOOL_SIZE" to "4"),
        )
        assertEquals("", overridden["NODE_OPTIONS"])
        assertEquals("4", overridden["UV_THREADPOOL_SIZE"])
    }
}
