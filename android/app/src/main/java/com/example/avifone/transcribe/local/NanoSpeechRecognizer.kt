package com.example.avifone.transcribe.local

import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.util.Log
import com.example.avifone.transcribe.speech.SpeechLanguage
import com.google.mlkit.genai.common.audio.AudioSource
import com.google.mlkit.genai.speechrecognition.SpeechRecognition
import com.google.mlkit.genai.speechrecognition.SpeechRecognizer
import com.google.mlkit.genai.speechrecognition.SpeechRecognizerOptions
import com.google.mlkit.genai.speechrecognition.SpeechRecognizerResponse
import com.google.mlkit.genai.speechrecognition.speechRecognizerOptions
import com.google.mlkit.genai.speechrecognition.speechRecognizerRequest
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.takeWhile
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Locale

/**
 * Google's on-device Gemini speech model through ML Kit ("advanced" mode; Pixel 10 and newer
 * and some other flagships). Android owns the model. Each utterance is a one-shot request with
 * the audio passed through a pipe. Throws when AICore refuses, which it may do while the app is
 * in the background or over its quota; [FallbackRecognizer] deals with that.
 */
class NanoSpeechRecognizer(override val modelId: String, language: SpeechLanguage) : TextRecognizer {
    override val preRollSeconds = 0f
    override val maxSegmentSeconds = 28f

    private val client = client(language)

    override fun transcribe(samples: FloatArray): String = runBlocking {
        val (readEnd, writeEnd) = ParcelFileDescriptor.createPipe()
        val source = AudioSource.fromPfd(readEnd, AudioSource.Mode.ONE_SHOT)
        try {
            withTimeout(TIMEOUT_MS) {
                // The pipe holds far less than an utterance, so it is filled while the model reads.
                // Closing the write end is what tells the model the utterance is over.
                val writer = launch(Dispatchers.IO) {
                    try {
                        ParcelFileDescriptor.AutoCloseOutputStream(writeEnd).use { it.write(pcm16(samples)) }
                    } catch (e: IOException) {
                        Log.d(TAG, "The model stopped reading: ${e.message}")
                    }
                }
                val text = StringBuilder()
                try {
                    client.startRecognition(speechRecognizerRequest { audioSource = source })
                        .takeWhile { it !is SpeechRecognizerResponse.CompletedResponse }
                        .collect { response ->
                            when (response) {
                                is SpeechRecognizerResponse.FinalTextResponse -> text.append(response.text).append(' ')
                                is SpeechRecognizerResponse.ErrorResponse -> throw response.e
                                else -> Unit
                            }
                        }
                } finally {
                    source.close()  // unblocks the writer if the model gave up early
                }
                writer.join()
                text.toString().replace(SPACES, " ").trim()
            }
        } finally {
            source.close()
            runCatching { writeEnd.close() }
        }
    }

    override fun close() = client.close()

    companion object {
        private const val TAG = "NanoSpeech"
        private const val TIMEOUT_MS = 20_000L
        private val SPACES = Regex("\\s+")

        /** Status and downloads are per client, so [language] matters there too. There is no detection. */
        fun client(language: SpeechLanguage): SpeechRecognizer = SpeechRecognition.getClient(
            speechRecognizerOptions {
                locale = Locale.forLanguageTag(if (language == SpeechLanguage.HINDI) "hi-IN" else "en-US")
                preferredMode = SpeechRecognizerOptions.Mode.MODE_ADVANCED
            }
        )

        internal fun pcm16(samples: FloatArray): ByteArray {
            val out = ByteBuffer.allocate(samples.size * 2).order(ByteOrder.LITTLE_ENDIAN)
            for (s in samples) out.putShort((s * 32767f).toInt().coerceIn(-32768, 32767).toShort())
            return out.array()
        }
    }
}

/**
 * Runs [primary], and when it throws, gives the same utterance to a fallback so no speech is
 * lost. The primary is then left alone for [retryMs] before it is tried again. The fallback is
 * loaded on first need. [onFallback] reports each change between the two: the reason for
 * switching to the fallback, or null when the primary works again.
 */
class FallbackRecognizer(
    private val primary: TextRecognizer,
    private val retryMs: Long = 30_000L,
    private val clock: () -> Long = SystemClock::elapsedRealtime,
    private val onFallback: (Exception?) -> Unit = {},
    private val createFallback: () -> TextRecognizer,
) : TextRecognizer {
    override val modelId = primary.modelId
    /** The caller cuts audio before it is known who decodes it, so use what suits every fallback. */
    override val preRollSeconds = 0f
    override val maxSegmentSeconds = minOf(primary.maxSegmentSeconds, LocalTranscriber.MAX_SEGMENT_SECONDS)

    private var fallback: TextRecognizer? = null
    private var retryAt: Long? = null

    override fun transcribe(samples: FloatArray): String {
        if (retryAt.let { it == null || clock() >= it }) {
            try {
                val text = primary.transcribe(samples)
                if (retryAt != null) onFallback(null)
                retryAt = null
                return text
            } catch (e: Exception) {
                if (retryAt == null) onFallback(e)
                retryAt = clock() + retryMs
            }
        }
        return (fallback ?: createFallback().also { fallback = it }).transcribe(samples)
    }

    override fun close() {
        primary.close()
        fallback?.close()
    }
}
