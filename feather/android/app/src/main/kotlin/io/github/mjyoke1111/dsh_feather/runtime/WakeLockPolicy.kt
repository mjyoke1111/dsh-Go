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
    private val onRenew: () -> Unit = onAcquire,
    private val renewThresholdMs: Long = DEFAULT_RENEW_THRESHOLD_MS,
    private val clockMs: () -> Long = { System.nanoTime() / 1_000_000L },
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

    private var lastAcquiredAtMs: Long = 0L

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

    /**
     * Renews an active WakeLock if it has been held for at least [renewThresholdMs],
     * preventing silent expiration during long (>30 min) agent turns.
     */
    @Synchronized
    fun renewIfNeeded(): Boolean {
        if (!isHeld || !shouldHold(engineRunning = engineRunning, turnRunning = turnRunning)) {
            return false
        }
        if (renewThresholdMs < 0L) return false
        val now = clockMs()
        if (now - lastAcquiredAtMs >= renewThresholdMs) {
            lastAcquiredAtMs = now
            onRenew()
            return true
        }
        return false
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
            lastAcquiredAtMs = clockMs()
            onAcquire()
        } else if (want && isHeld) {
            if (renewThresholdMs >= 0L) {
                val now = clockMs()
                if (now - lastAcquiredAtMs >= renewThresholdMs) {
                    lastAcquiredAtMs = now
                    onRenew()
                }
            }
        } else if (!want && isHeld) {
            isHeld = false
            lastAcquiredAtMs = 0L
            onRelease()
        }
        return isHeld
    }

    companion object {
        const val DEFAULT_TIMEOUT_MS: Long = 30L * 60L * 1000L
        const val DEFAULT_RENEW_THRESHOLD_MS: Long = 20L * 60L * 1000L

        fun shouldHold(engineRunning: Boolean, turnRunning: Boolean): Boolean =
            engineRunning && turnRunning
    }
}
