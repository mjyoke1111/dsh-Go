package io.github.ccch1mneyyy.dsh_app.nativemedia

private const val REMOVED_MESSAGE = "On-device ONNX speech models removed in DSH Feather"

/** Stub: Silero VAD ONNX model and ONNX Runtime are stripped in DSH Feather. */
class OrtSilero(@Suppress("UNUSED_PARAMETER") bytes: ByteArray) : NeuralGate.VadModel {
    init {
        throw UnsupportedOperationException(REMOVED_MESSAGE)
    }

    override fun probability(frame: ShortArray): Float = throw UnsupportedOperationException(REMOVED_MESSAGE)

    override fun reset() = Unit

    override fun close() = Unit
}

/** Stub: smart-turn ONNX model and ONNX Runtime are stripped in DSH Feather. */
class OrtSmartTurn(@Suppress("UNUSED_PARAMETER") bytes: ByteArray) : NeuralGate.TurnModel {
    init {
        throw UnsupportedOperationException(REMOVED_MESSAGE)
    }

    override fun probability(audio: FloatArray): Float = throw UnsupportedOperationException(REMOVED_MESSAGE)

    override fun close() = Unit
}
