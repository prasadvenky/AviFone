package com.example.avifone.transcribe.local

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class FallbackRecognizerTest {

    private class Fake(override val modelId: String, var fails: Boolean = false) : TextRecognizer {
        override val preRollSeconds = 0.5f
        override val maxSegmentSeconds = 28f
        var calls = 0
        var closed = false
        override fun transcribe(samples: FloatArray): String {
            calls++
            if (fails) throw IllegalStateException("blocked")
            return modelId
        }
        override fun close() { closed = true }
    }

    @Test
    fun fallsBackWithoutLosingTheUtteranceThenRecovers() {
        val primary = Fake("nano")
        val standIn = Fake("standin")
        var now = 0L
        var loads = 0
        val changes = mutableListOf<Boolean>()
        val r = FallbackRecognizer(primary, retryMs = 100, clock = { now }, onFallback = { changes += it != null }) { loads++; standIn }
        val audio = FloatArray(1)

        assertEquals("nano", r.transcribe(audio))
        assertEquals("the fallback is only loaded when needed", 0, loads)

        primary.fails = true
        assertEquals("standin", r.transcribe(audio))
        assertEquals("standin", r.transcribe(audio))
        assertEquals("not retried straight away", 2, primary.calls)
        now = 100
        assertEquals("standin", r.transcribe(audio))
        assertEquals(3, primary.calls)

        primary.fails = false
        now = 200
        assertEquals("nano", r.transcribe(audio))
        assertEquals(listOf(true, false), changes)
        assertEquals(1, loads)

        r.close()
        assertTrue(primary.closed && standIn.closed)
    }

    @Test
    fun convertsToLittleEndianPcmWithoutOverflow() {
        assertEquals(
            listOf<Byte>(0, 0, -1, 127, 0, -128),
            NanoSpeechRecognizer.pcm16(floatArrayOf(0f, 1.5f, -1.5f)).toList(),
        )
    }
}
