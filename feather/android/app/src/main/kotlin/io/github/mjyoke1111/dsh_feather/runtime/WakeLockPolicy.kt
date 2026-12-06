package io.github.mjyoke1111.dsh_feather.runtime

/**
 * Pure testable state machine controlling DSH Feather's partial CPU WakeLock.
 *
 * A partial WakeLock is held ONLY while `engineRunning && turnRunning`.
 * Ending the turn or stopping the engine immediately releases the WakeLock so
 * Android Doze is never blocked while the app is idle.
 */
class WakeLockPolicy(
    private val onAcquire: () -> Unit = {},
    private val onRelease: () -> Unit = {},
) {
    @Volatile
    var engineRunning: Boolean = false
        private set

    @Volatile
    var turnRunning: Boolean = false
        private set

    @Volatile
    var isHeld: Boolean = false
        private set

    @Synchronized
    fun setEngineRunning(running: Boolean): Boolean {
        engineRunning = running
        if (!running) {
            turnRunning = false
        }
        return reconcile()
    }

    @Synchronized
    fun setTurnRunning(running: Boolean): Boolean {
        turnRunning = running
        return reconcile()
    }

    @Synchronized
    fun reset(): Boolean {
        engineRunning = false
        turnRunning = false
        return reconcile()
    }

    private fun reconcile(): Boolean {
        val want = shouldHold(engineRunning = engineRunning, turnRunning = turnRunning)
        if (want && !isHeld) {
            isHeld = true
            onAcquire()
        } else if (!want && isHeld) {
            isHeld = false
            onRelease()
        }
        return isHeld
    }

    companion object {
        fun shouldHold(engineRunning: Boolean, turnRunning: Boolean): Boolean =
            engineRunning && turnRunning
    }
}
