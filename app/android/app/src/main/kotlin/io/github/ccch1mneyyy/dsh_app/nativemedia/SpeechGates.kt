package io.github.ccch1mneyyy.dsh_app.nativemedia

import android.content.res.AssetManager

/**
 * On-device ONNX speech models (Silero VAD + smart-turn) are stripped in DSH Feather;
 * voice calls always use the lightweight energy gate ([SpeechGate]).
 */
object SpeechGates {
    fun create(
        @Suppress("UNUSED_PARAMETER") assets: AssetManager,
        echoCancelled: Boolean,
        @Suppress("UNUSED_PARAMETER") marks: NativeTrial.Marks,
    ): TurnGate = SpeechGate(echoCancelled)
}
