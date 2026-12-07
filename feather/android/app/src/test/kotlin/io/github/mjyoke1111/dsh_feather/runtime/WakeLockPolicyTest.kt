package io.github.mjyoke1111.dsh_feather.runtime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class WakeLockPolicyTest {

    @Test
    fun shouldHoldOnlyWhenEngineAndTurnAreBothRunning() {
        assertFalse(WakeLockPolicy.shouldHold(engineRunning = false, turnRunning = false))
        assertFalse(WakeLockPolicy.shouldHold(engineRunning = true, turnRunning = false))
        assertFalse(WakeLockPolicy.shouldHold(engineRunning = false, turnRunning = true))
        assertTrue(WakeLockPolicy.shouldHold(engineRunning = true, turnRunning = true))
    }

    @Test
    fun acquiresOnActiveTurnAndReleasesOnTurnEndIdempotently() {
        var acquires = 0
        var releases = 0
        val policy = WakeLockPolicy(
            onAcquire = { acquires++ },
            onRelease = { releases++ },
        )

        assertFalse(policy.setEngineRunning(true))
        assertFalse(policy.isHeld)
        assertEquals(0, acquires)
        assertEquals(0, releases)

        assertTrue(policy.setTurnRunning(true))
        assertTrue(policy.isHeld)
        assertEquals(1, acquires)
        assertEquals(0, releases)

        // Repeated true calls must not re-acquire.
        assertTrue(policy.setTurnRunning(true))
        assertTrue(policy.setEngineRunning(true))
        assertEquals(1, acquires)
        assertEquals(0, releases)

        assertFalse(policy.setTurnRunning(false))
        assertFalse(policy.isHeld)
        assertEquals(1, acquires)
        assertEquals(1, releases)

        // Repeated false calls must not re-release.
        assertFalse(policy.setTurnRunning(false))
        assertEquals(1, releases)
    }

    @Test
    fun turnStartedWhileEngineStoppedNeverAcquires() {
        var acquires = 0
        var releases = 0
        val policy = WakeLockPolicy(
            onAcquire = { acquires++ },
            onRelease = { releases++ },
        )

        assertFalse(policy.setTurnRunning(true))
        assertFalse(policy.isHeld)
        assertEquals(0, acquires)
        assertEquals(0, releases)

        assertFalse(policy.setTurnRunning(false))
        assertEquals(0, acquires)
        assertEquals(0, releases)
    }

    @Test
    fun stoppingEngineReleasesActiveWakeLockAndClearsStaleTurnState() {
        var acquires = 0
        var releases = 0
        val policy = WakeLockPolicy(
            onAcquire = { acquires++ },
            onRelease = { releases++ },
        )

        policy.setEngineRunning(true)
        policy.setTurnRunning(true)
        assertTrue(policy.isHeld)
        assertEquals(1, acquires)

        assertFalse(policy.setEngineRunning(false))
        assertFalse(policy.isHeld)
        assertFalse(policy.turnRunning)
        assertEquals(1, releases)

        // Starting the engine again later stays released until a new turn starts.
        assertFalse(policy.setEngineRunning(true))
        assertFalse(policy.isHeld)
        assertEquals(1, acquires)

        assertTrue(policy.setTurnRunning(true))
        assertTrue(policy.isHeld)
        assertEquals(2, acquires)
    }

    @Test
    fun resetReleasesHeldWakeLock() {
        var releases = 0
        val policy = WakeLockPolicy(onRelease = { releases++ })

        policy.setEngineRunning(true)
        policy.setTurnRunning(true)
        assertTrue(policy.isHeld)

        assertFalse(policy.reset())
        assertFalse(policy.isHeld)
        assertFalse(policy.engineRunning)
        assertFalse(policy.turnRunning)
        assertEquals(1, releases)
    }

    @Test
    fun renewsWakeLockWhenNearingExpirationDuringLongTurns() {
        var nowMs = 1_000L
        var acquires = 0
        var renews = 0
        var releases = 0
        val policy = WakeLockPolicy(
            onAcquire = { acquires++ },
            onRelease = { releases++ },
            onRenew = { renews++ },
            renewThresholdMs = WakeLockPolicy.DEFAULT_RENEW_THRESHOLD_MS,
            clockMs = { nowMs },
        )

        assertFalse(policy.renewIfNeeded())
        policy.setEngineRunning(true)
        policy.setTurnRunning(true)
        assertEquals(1, acquires)
        assertEquals(0, renews)

        // Before threshold (19 min): neither setTurnRunning(true) nor renewIfNeeded() renews.
        nowMs += 19L * 60L * 1000L
        assertTrue(policy.setTurnRunning(true))
        assertFalse(policy.renewIfNeeded())
        assertEquals(1, acquires)
        assertEquals(0, renews)

        // At threshold (20 min): renewIfNeeded() renews once and resets window.
        nowMs += 1L * 60L * 1000L
        assertTrue(policy.renewIfNeeded())
        assertEquals(1, renews)
        assertFalse(policy.renewIfNeeded())
        assertEquals(1, renews)

        // Another 25 min later (45 min total turn): setTurnRunning(true) also renews cleanly.
        nowMs += 25L * 60L * 1000L
        assertTrue(policy.setTurnRunning(true))
        assertEquals(2, renews)

        // After turn stops, renewIfNeeded() does nothing.
        policy.setTurnRunning(false)
        assertEquals(1, releases)
        nowMs += 30L * 60L * 1000L
        assertFalse(policy.renewIfNeeded())
        assertEquals(2, renews)
    }
}
