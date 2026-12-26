package com.example.avifone.transcribe

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class TranscriptCleanupTest {

    private fun english(original: String, reply: String) = TranscriptCleanup.accept(original, reply, english = true)
    private fun other(original: String, reply: String) = TranscriptCleanup.accept(original, reply, english = false)

    @Test
    fun acceptsPunctuationCapitalsAndDroppedHesitations() {
        assertEquals("So I think we don't go.", english("so um i, uh, i think we don’t go", "So I think we don't go."))
        assertEquals("The train leaves at 10:30.", english("the the train leaves at 10:30", "\"The train leaves at 10:30.\""))
        assertEquals("Hello there.", english("hello there", "<think>\n</think>\nHello\nthere."))
    }

    @Test
    fun rejectsChangedAddedMissingOrReorderedWords() {
        assertNull(english("we can not go", "We can go."))
        assertNull(english("send it to ben", "Send it to Dan."))
        assertNull(english("what time is it", "What time is it? It is noon."))
        assertNull(english("is it late", "It is late."))
        assertNull(english("we should go now", "We should"))
        assertNull(english("hello there", "Here is the cleaned line: Hello there."))
    }

    @Test
    fun keepsRepeatsAndSymbolsThatCarryMeaning() {
        assertNull(english("call five five one", "Call five one."))
        assertNull(english("it was very very good", "It was very good."))
        assertNull(english("it costs $5", "It costs 5."))
        assertNull(english("it is -5 outside", "It is 5 outside."))
        assertNull(english("about 3.5 percent", "About 35 percent."))
        assertNull(english("uh huh", "Huh."))
    }

    @Test
    fun rejectsEmptyRepliesAndMarkup() {
        assertNull(english("um", ""))
        assertNull(english("um", "."))
        assertNull(english("hello there", "**Hello there.**"))
    }

    @Test
    fun englishFillersAreRealWordsElsewhere() {
        assertNull(other("wir treffen uns um acht", "Wir treffen uns acht."))
        assertEquals("मैं कल आऊँगा।", other("uh मैं कल आऊँगा", "मैं कल आऊँगा।"))
        assertNull(other("मैं कल नहीं आऊँगा", "मैं कल आऊँगा।"))
    }
}
