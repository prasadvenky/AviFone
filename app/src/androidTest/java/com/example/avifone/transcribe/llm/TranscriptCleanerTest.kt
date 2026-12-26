package com.example.avifone.transcribe.llm

import android.content.Intent
import android.util.Log
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.example.avifone.MainActivity
import com.example.avifone.transcribe.TranscriptCleaner
import com.example.avifone.transcribe.TranscriptCleanup
import com.google.mlkit.genai.common.FeatureStatus
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * Cleans synthetic lines with the real on-device models and reports how many replies pass
 * [TranscriptCleanup.accept]. Each test is skipped when its model isn't on the device.
 * Gemini Nano only answers the foreground app, so that test opens AviFone; unlock the phone first.
 */
@RunWith(AndroidJUnit4::class)
class TranscriptCleanerTest {

    private val context = InstrumentationRegistry.getInstrumentation().targetContext

    @Test
    fun liteRtCleansLines() {
        val model = ModelCatalog.DEFAULT
        val file = File(context.filesDir, "models/llm/${model.fileName}")
        assumeTrue("Model not downloaded yet: ${file.path}", file.exists())
        LiteRtLmSummarizer(model, file, Dispatchers.Default, File(context.cacheDir, "litertlm-test")).use(::check)
    }

    @Test
    fun nanoCleansLines() {
        assumeTrue("No Gemini Nano", runBlocking { NanoSummarizer.status() } == FeatureStatus.AVAILABLE)
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val activity = instrumentation.startActivitySync(
            Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        )
        try {
            check(NanoSummarizer())
        } finally {
            instrumentation.runOnMainSync { activity.finish() }
        }
    }

    private fun check(cleaner: TranscriptCleaner) = runBlocking {
        val accepted = LINES.count { line ->
            val started = System.currentTimeMillis()
            val reply = cleaner.clean(line)
            val result = TranscriptCleanup.accept(line, reply, english = true)
            Log.i("CleanerTest", "${System.currentTimeMillis() - started} ms | $line | $reply | accepted=${result != null}")
            result != null
        }
        Log.i("CleanerTest", "${cleaner.javaClass.simpleName}: $accepted of ${LINES.size} accepted")
        assertTrue("only $accepted of ${LINES.size} replies kept the wording", accepted * 2 >= LINES.size)
    }

    companion object {
        private val LINES = listOf(
            "um so are we still doing the portland trip next weekend",
            "i think so i checked the train there's one at eight on friday morning",
            "uh eight is fine did you book the hotel yet",
            "not yet i i wanted to confirm with chloe first",
            "i can come but i have to be back by sunday evening for work",
            "what time does the the train get in",
        )
    }
}
