package com.example.avifone.transcribe.local

import android.accessibilityservice.AccessibilityService
import android.content.Intent
import android.os.PowerManager
import android.util.Log
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.example.avifone.MainActivity
import com.example.avifone.transcribe.speech.SpeechLanguage
import com.example.avifone.transcribe.speech.SpeechModelCatalog
import com.google.mlkit.genai.common.DownloadStatus
import com.google.mlkit.genai.common.FeatureStatus
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.nio.ByteBuffer
import java.nio.ByteOrder

/** Google's speech model on synthetic audio, on screen then in the background, then with the screen off. */
@RunWith(AndroidJUnit4::class)
class NanoSpeechTest {

    private val instrumentation = InstrumentationRegistry.getInstrumentation()

    /** The first turn (6.9 s) of the synthetic recording. */
    private fun firstTurn(): FloatArray {
        val bytes = instrumentation.context.assets.open("conversation4_16k.wav").use { it.readBytes() }
        val buf = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
        var pos = 12
        while (String(bytes, pos, 4) != "data") pos += 8 + buf.getInt(pos + 4)
        return FloatArray((6.9 * 16_000).toInt()) { buf.getShort(pos + 8 + it * 2) / 32768f }
    }

    /** The background result is only reported: whether Android allows it isn't ours to assert. */
    @Test
    fun onScreenThenInBackgroundThenAsleep() = withNanoOnScreen {
        val audio = firstTurn()
        NanoSpeechRecognizer(SpeechModelCatalog.GEMINI_NANO.id, SpeechLanguage.ENGLISH).use { nano ->
            fun attempt(where: String): String? {
                val started = System.currentTimeMillis()
                val result = runCatching { nano.transcribe(audio) }
                Log.i(TAG, "$where: ${System.currentTimeMillis() - started} ms, $result")
                return result.getOrNull()
            }
            val text = attempt("on screen").orEmpty()
            assertTrue("unexpected text: $text", "trail" in text.lowercase())
            instrumentation.uiAutomation.performGlobalAction(AccessibilityService.GLOBAL_ACTION_HOME)
            for (wait in listOf(2_000L, 8_000L)) {
                Thread.sleep(wait)
                attempt("background, ${wait / 1000} s later")
            }
            instrumentation.uiAutomation.executeShellCommand("input keyevent KEYCODE_SLEEP").close()
            repeat(4) {
                Thread.sleep(8_000)
                val on = instrumentation.targetContext.getSystemService(PowerManager::class.java).isInteractive
                attempt("asleep, screen ${if (on) "on" else "off"}, ${(it + 1) * 8} s later")
            }
        }
    }

    companion object {
        private const val TAG = "NanoSpeechTest"

        /** Opens AviFone, makes sure Android's model is there (downloading it if needed), runs [block]. */
        fun withNanoOnScreen(block: () -> Unit) {
            val instrumentation = InstrumentationRegistry.getInstrumentation()
            val activity = instrumentation.startActivitySync(
                Intent(instrumentation.targetContext, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            )
            try {
                val status = runBlocking {
                    NanoSpeechRecognizer.client(SpeechLanguage.ENGLISH).use { client ->
                        val before = runCatching { client.checkStatus() }.getOrElse { Log.w(TAG, it); FeatureStatus.UNAVAILABLE }
                        Log.i(TAG, "status: $before (0 unavailable, 1 downloadable, 2 downloading, 3 available)")
                        if (before == FeatureStatus.DOWNLOADABLE || before == FeatureStatus.DOWNLOADING) {
                            client.download().collect { if (it !is DownloadStatus.DownloadProgress) Log.i(TAG, "download: $it") }
                            client.checkStatus()
                        } else {
                            before
                        }
                    }
                }
                assumeTrue("No Gemini Nano speech here (status $status)", status == FeatureStatus.AVAILABLE)
                block()
            } finally {
                instrumentation.runOnMainSync { activity.finish() }
            }
        }
    }
}
