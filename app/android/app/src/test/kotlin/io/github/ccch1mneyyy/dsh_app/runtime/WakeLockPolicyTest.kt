package io.github.ccch1mneyyy.dsh_app.runtime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class WakeLockPolicyTest {
    @Test fun runtimeWakeLockIsReleasedWhileIdle() {
        assertFalse(WakeLockPolicy.shouldHoldRuntimeWakeLock(installing = false, starting = false, turnRunning = false))
    }

    @Test fun runtimeWakeLockCoversAllInstallStartupAndTurnCombinations() {
        val values = listOf(false, true)
        for (installing in values) {
            for (starting in values) {
                for (turnRunning in values) {
                    assertEquals(
                        "installing=$installing starting=$starting turnRunning=$turnRunning",
                        installing || starting || turnRunning,
                        WakeLockPolicy.shouldHoldRuntimeWakeLock(installing, starting, turnRunning),
                    )
                }
            }
        }
    }

    @Test fun remoteWakeLockRequiresLiveBackgroundTurn() {
        assertTrue(WakeLockPolicy.shouldHoldRemoteWakeLock(remoteActive = true, inBackground = true, turnRunning = true))
        assertFalse(WakeLockPolicy.shouldHoldRemoteWakeLock(remoteActive = true, inBackground = true, turnRunning = false))
        assertFalse(WakeLockPolicy.shouldHoldRemoteWakeLock(remoteActive = true, inBackground = false, turnRunning = true))
        assertFalse(WakeLockPolicy.shouldHoldRemoteWakeLock(remoteActive = false, inBackground = true, turnRunning = true))
    }

    @Test fun remoteWakeLockCoversAllStateCombinations() {
        val values = listOf(false, true)
        for (remoteActive in values) {
            for (inBackground in values) {
                for (turnRunning in values) {
                    assertEquals(
                        "remoteActive=$remoteActive inBackground=$inBackground turnRunning=$turnRunning",
                        remoteActive && inBackground && turnRunning,
                        WakeLockPolicy.shouldHoldRemoteWakeLock(remoteActive, inBackground, turnRunning),
                    )
                }
            }
        }
    }
}
