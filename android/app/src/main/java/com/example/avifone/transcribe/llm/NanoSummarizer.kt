package com.example.avifone.transcribe.llm

import android.util.Log
import com.example.avifone.transcribe.ConversationSummary
import com.example.avifone.transcribe.Summarizer
import com.example.avifone.transcribe.SummaryJson
import com.example.avifone.transcribe.SummaryPrompt
import com.example.avifone.transcribe.TranscriptCleaner
import com.example.avifone.transcribe.TranscriptCleanup
import com.google.mlkit.genai.common.DownloadStatus
import com.google.mlkit.genai.common.FeatureStatus
import com.google.mlkit.genai.prompt.Generation
import com.google.mlkit.genai.prompt.TextPart
import com.google.mlkit.genai.prompt.generateContentRequest
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Summaries and transcript cleanup from Gemini Nano through the ML Kit Prompt API. Android's AICore service owns
 * the model, so there is nothing for us to download or store; it only exists on recent
 * flagship phones.
 */
class NanoSummarizer : Summarizer, TranscriptCleaner {

    override val label = "Gemini Nano · on device"

    private val model by lazy { Generation.getClient() }

    override suspend fun summarize(transcript: String, nowMs: Long): ConversationSummary {
        val request = generateContentRequest(TextPart(SummaryPrompt.local(transcript))) {
            temperature = 0.3f
            maxOutputTokens = 512
        }
        val response = model.generateContent(request)
        // The answer is conversation text, so it is deliberately not logged.
        return SummaryJson.parse(response.candidates.firstOrNull()?.text.orEmpty(), nowMs)
    }

    override suspend fun clean(text: String): String {
        val request = generateContentRequest(TextPart(TranscriptCleanup.prompt(text))) {
            temperature = 0f
            maxOutputTokens = 256
        }
        return model.generateContent(request).candidates.firstOrNull()?.text.orEmpty()
    }

    companion object {
        private const val TAG = "GeminiNano"

        /**
         * A [FeatureStatus] constant, or null when AICore can't be reached at all (the
         * emulator, phones without it). Never throws.
         */
        suspend fun status(): Int? = try {
            withTimeoutOrNull(10_000) { Generation.getClient().checkStatus() }
        } catch (e: Exception) {
            Log.i(TAG, "Gemini Nano not reachable: ${e.message}")
            null
        }

        fun download(): Flow<DownloadStatus> = Generation.getClient().download()
    }
}
