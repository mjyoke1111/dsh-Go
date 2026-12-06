package io.github.ccch1mneyyy.dsh_app.phone.a11y

import android.content.Context
import android.graphics.Bitmap

/** Stub: bundled ML Kit Chinese OCR is stripped in DSH Feather; phone control continues via accessibility trees. */
internal class MlKitSession private constructor() {
    fun start(
        @Suppress("UNUSED_PARAMETER") bitmap: Bitmap,
        beforeProcess: () -> Boolean,
        accepting: () -> Boolean,
        complete: (LocalOcrResult) -> Unit,
    ): Boolean {
        if (!beforeProcess()) return false
        complete(
            if (!accepting()) LocalOcrResult.Unavailable(LocalOcrResult.Reason.CANCELLED)
            else LocalOcrResult.Unavailable(LocalOcrResult.Reason.NOT_INSTALLED),
        )
        return true
    }

    fun close() = Unit

    companion object {
        fun create(@Suppress("UNUSED_PARAMETER") context: Context): MlKitSession = MlKitSession()
    }
}
