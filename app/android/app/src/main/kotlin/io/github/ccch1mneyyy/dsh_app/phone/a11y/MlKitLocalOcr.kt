package io.github.ccch1mneyyy.dsh_app.phone.a11y

import android.content.Context
import android.graphics.Bitmap
import android.os.SystemClock

/**
 * Process owner for local OCR policy state. Bundled ML Kit Chinese OCR is stripped
 * in DSH Feather, so recognition cleanly reports [LocalOcrResult.Reason.NOT_INSTALLED]
 * while phone control continues via accessibility trees.
 */
internal class MlKitLocalOcr private constructor(context: Context) : LocalOcr {
    private val app = context.applicationContext
    private val gate = Object()
    private var switchedOn = app.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean(KEY, true)
    private var epoch = 0L

    val enabled: Boolean get() = synchronized(gate) { switchedOn }

    /** Snapshot for the caller's same-observation read/format boundary; ON does not revive an old epoch. */
    internal fun enabledEpoch(): Long? = synchronized(gate) { if (switchedOn) epoch else null }

    override val unavailableReason: LocalOcrResult.Reason
        get() = if (enabled) LocalOcrResult.Reason.NOT_INSTALLED else LocalOcrResult.Reason.DISABLED

    /** Memory publication only. The settings owner separately orders and checks persistence. */
    fun setEnabled(value: Boolean) {
        synchronized(gate) {
            if (switchedOn == value) return
            switchedOn = value
            epoch++
        }
    }

    override fun recognize(bitmap: Bitmap, deadlineUptimeMs: Long, cancelled: () -> Boolean): LocalOcrResult {
        val stopped = Thread.currentThread().isInterrupted || cancelled()
        val expired = SystemClock.uptimeMillis() >= deadlineUptimeMs
        return synchronized(gate) {
            when {
                !switchedOn -> LocalOcrResult.Unavailable(LocalOcrResult.Reason.DISABLED)
                stopped -> LocalOcrResult.Unavailable(LocalOcrResult.Reason.CANCELLED)
                expired -> LocalOcrResult.Unavailable(LocalOcrResult.Reason.DEADLINE)
                else -> LocalOcrResult.Unavailable(LocalOcrResult.Reason.NOT_INSTALLED)
            }
        }
    }

    companion object {
        internal const val PREFS = "dsh_phone_local_ocr"
        internal const val KEY = "enabled"
        private const val MAX_COPY_BYTES = 32L * 1024 * 1024
        private const val MAX_PIXELS = MAX_COPY_BYTES / 4

        internal fun acceptsCopyDimensions(width: Int, height: Int): Boolean =
            width > 0 && height > 0 && width.toLong() * height.toLong() <= MAX_PIXELS

        @Volatile private var instance: MlKitLocalOcr? = null

        fun get(context: Context): MlKitLocalOcr = instance ?: synchronized(this) {
            instance ?: MlKitLocalOcr(context).also { instance = it }
        }
    }
}
