package io.github.ccch1mneyyy.dsh_app.nativemedia

import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class OrtSpeechModelsTest {
    @Test fun onnxSpeechModelsReportUnavailableInFeather() {
        val vadError = assertThrows(UnsupportedOperationException::class.java) {
            OrtSilero(ByteArray(0))
        }
        val turnError = assertThrows(UnsupportedOperationException::class.java) {
            OrtSmartTurn(ByteArray(0))
        }
        assertTrue(vadError.message.orEmpty().contains("ONNX"))
        assertTrue(turnError.message.orEmpty().contains("ONNX"))
    }
}
