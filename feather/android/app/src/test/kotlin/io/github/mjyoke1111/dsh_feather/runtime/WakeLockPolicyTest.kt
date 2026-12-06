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
}
