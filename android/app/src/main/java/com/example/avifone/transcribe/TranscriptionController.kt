package com.example.avifone.transcribe

import android.annotation.SuppressLint
import android.content.Context
import android.util.Log
import androidx.core.content.edit
import com.example.avifone.AudioEngine
import com.example.avifone.DownloadNotice
import com.example.avifone.ListenController
import com.example.avifone.ModelDownloadService
import com.example.avifone.transcribe.llm.LocalModelManager
import com.example.avifone.transcribe.local.FallbackRecognizer
import com.example.avifone.transcribe.local.LocalTranscriber
import com.example.avifone.transcribe.local.LocalUtterance
import com.example.avifone.transcribe.local.TextRecognizer
import com.example.avifone.transcribe.speech.SpeechLanguage
import com.example.avifone.transcribe.speech.SpeechModel
import com.example.avifone.transcribe.speech.SpeechModelCatalog
import com.example.avifone.transcribe.speech.SpeechModelManager
import com.google.ai.edge.litertlm.LiteRtLmJniException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File
import java.util.concurrent.Executors
import kotlin.math.abs

data class SpeakerInfo(val label: String, val name: String, val colorIndex: Int)

data class ConversationUiState(
    val consentGiven: Boolean = false,
    val transcribing: Boolean = false,
    /** The on-device speech models are being loaded (first start only). */
    val loadingModels: Boolean = false,
    /** Someone is talking right now (voice activity detector). */
    val speechActive: Boolean = false,
    /** Peak microphone level over the last pump interval, 0..1 linear. */
    val micLevel: Float = 0f,
    /** The microphone has delivered nothing but silence for several seconds. */
    val micSilent: Boolean = false,
    /** The native capture buffer overflowed during this session, so some audio was never heard. */
    val audioDropped: Boolean = false,
    /** The speech model chosen in Settings; it may not be downloaded yet. */
    val speechModel: SpeechModel = SpeechModelCatalog.DEFAULT,
    val speechLanguage: SpeechLanguage = SpeechLanguage.ENGLISH,
    /** Download state of every model in the catalogue, by id. */
    val speechModels: Map<String, LocalModelState> = emptyMap(),
    /** The model actually loaded for transcription: the built-in one until the chosen model is downloaded. */
    val activeSpeechModel: SpeechModel? = null,
    /** The model standing in while Android refuses to run [activeSpeechModel]. */
    val speechFallback: SpeechModel? = null,
    val lines: List<TranscriptLine> = emptyList(),
    /** Every label used in [lines] (including merged ones) -> who it is now. */
    val speakers: Map<String, SpeakerInfo> = emptyMap(),
    val localEngine: LocalEngine = LocalEngine.NONE,
    val localModel: LocalModelState = LocalModelState.Probing,
    /** "Gemini Nano" or the downloadable model's name, for the Local AI card. */
    val localModelName: String = "",
    val summary: ConversationSummary? = null,
    /** Which summarizer wrote [summary]. */
    val summaryLabel: String? = null,
    val summarizing: Boolean = false,
    /** Show transcript lines tidied by the model on this phone. */
    val cleanupEnabled: Boolean = false,
    val message: String? = null,
)

/**
 * App-wide owner of the conversation session:
 *
 *   ListenController capture (raw mic) -> resample to 16 kHz -> LocalTranscriber
 *     (on-device VAD + speech-to-text + speaker labels) -> 15-minute Transcript
 *     -> summary of the text by a model on the phone
 *        (Local AI: Gemini Nano where it exists, otherwise a downloaded LiteRT-LM model).
 *
 * Audio and text never leave the device; the network is only used to
 * download models. Optionally the same local model also tidies
 * each transcript line. On disk: the consent flag, the settings, and the downloaded models.
 */
class TranscriptionController private constructor(private val context: Context) {

    private val listen = ListenController.get(context)
    private val prefs = context.getSharedPreferences("avifone", Context.MODE_PRIVATE)

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    /** The native speech stack isn't thread-safe; all of it runs on this one thread. */
    private val speechThread = Executors.newSingleThreadExecutor { Thread(it, "local-speech") }
        .asCoroutineDispatcher()
    private var transcriber: LocalTranscriber? = null  // speech thread only; kept across sessions
    private var loadedLanguage: SpeechLanguage? = null  // speech thread only
    private val localModels = LocalModelManager(context, scope)
    private val speechModels = SpeechModelManager(context, scope)

    private val registry = SpeakerRegistry()
    private val transcript = Transcript()
    private var transcriptVersion = 0
    private var summarizedVersion = 0

    private var pumpJob: Job? = null
    private var summaryJob: Job? = null

    /** One request at a time to the on-device model, shared by summaries and cleanup. */
    private val localAi = Mutex()
    /** Lines that need no (further) cleanup, and failed attempts per line. Main thread only. */
    private val cleanupDone = mutableSetOf<Long>()
    private val cleanupFailures = mutableMapOf<Long, Int>()

    private val _state = MutableStateFlow(
        ConversationUiState(
            consentGiven = prefs.getBoolean(KEY_CONSENT, false),
            speechModel = SpeechModelCatalog.byId(prefs.getString(KEY_SPEECH_MODEL, null)) ?: SpeechModelCatalog.DEFAULT,
            speechLanguage = SpeechLanguage.fromPref(prefs.getString(KEY_SPEECH_LANGUAGE, null)) ?: SpeechLanguage.ENGLISH,
            speechModels = speechModels.states.value,
            cleanupEnabled = prefs.getBoolean(KEY_CLEANUP, false),
        )
    )
    val state: StateFlow<ConversationUiState> = _state

    init {
        // The notification's Stop turns capture off underneath us.
        scope.launch {
            listen.state.collect { s -> if (!s.capturing && _state.value.transcribing) stopPipeline() }
        }
        scope.launch {
            localModels.engine.collect { engine ->
                _state.update { it.copy(localEngine = engine, localModelName = localModels.modelName) }
            }
        }
        scope.launch {
            localModels.state.collect { model ->
                _state.update { it.copy(localModel = model) }
                // The model just became usable: summarize what we already have.
                if (model == LocalModelState.Ready) {
                    summarizedVersion = NEVER_SUMMARIZED
                    summarizeIfChanged()
                }
            }
        }
        scope.launch {
            speechModels.states.collect { states ->
                _state.update { it.copy(speechModels = states) }
                // A download finished or a model was deleted: the effective model may have changed.
                applyRecognizer()
            }
        }
        scope.launch {
            // Keeps the network while a model downloads and the app isn't on screen.
            _state.map(::downloadNotice).distinctUntilChanged().collect { ModelDownloadService.show(context, it) }
        }
        scope.launch { cleanLines() }
        speechModels.probeSystem(_state.value.speechLanguage)
        localModels.probe()
        forgetCloudSettings()
    }

    /** The downloads this app runs itself; Android fetches the Gemini Nano models on its own. */
    private fun downloadNotice(state: ConversationUiState): DownloadNotice? {
        val busy = buildList {
            for ((id, model) in state.speechModels) {
                if (id != SpeechModelCatalog.GEMINI_NANO.id) add((SpeechModelCatalog.byId(id)?.displayName ?: id) to model)
            }
            if (state.localEngine == LocalEngine.LITERT) add(state.localModelName to state.localModel)
        }.filter { (_, model) ->
            model is LocalModelState.Downloading || model == LocalModelState.Verifying || model == LocalModelState.Installing
        }
        if (busy.isEmpty()) return null
        val downloads = busy.mapNotNull { it.second as? LocalModelState.Downloading }
        val total = downloads.sumOf { it.totalBytes ?: 0L }
        return DownloadNotice(
            modelNames = busy.joinToString { it.first },
            percent = if (total > 0) (downloads.sumOf { it.bytes } * 100 / total).toInt() else null,
        )
    }

    /** Versions before 4.0 had Cloud AI; drop its setting and any stored Google sign-in. */
    private fun forgetCloudSettings() {
        if (prefs.contains("summary_mode")) prefs.edit { remove("summary_mode") }
        File(context.dataDir, "shared_prefs").listFiles()
            ?.map { it.name.removeSuffix(".xml") }
            ?.filter { it.startsWith("com.google.firebase.") }
            ?.forEach(context::deleteSharedPreferences)
    }

    // ---- Speech model (Settings) ----

    /** Chooses the model for transcription; takes effect from the next utterance if running. */
    fun setSpeechModel(model: SpeechModel) {
        if (_state.value.speechModel == model) return
        prefs.edit { putString(KEY_SPEECH_MODEL, model.id) }
        _state.update { it.copy(speechModel = model) }
        applyRecognizer()
    }

    fun setSpeechLanguage(language: SpeechLanguage) {
        if (_state.value.speechLanguage == language) return
        prefs.edit { putString(KEY_SPEECH_LANGUAGE, language.code) }
        _state.update { it.copy(speechLanguage = language) }
        speechModels.probeSystem(language)
        applyRecognizer()
    }

    fun downloadSpeechModel(id: String) = speechModels.download(id)

    fun cancelSpeechDownload(id: String) = speechModels.cancel(id)

    fun deleteSpeechModel(id: String) = speechModels.delete(id)

    /** This phone's RAM, so Settings can warn before a model that won't fit. */
    val totalRamMb: Int get() = speechModels.totalRamMb

    /** The model that should be transcribing now: the chosen one if installed, else the built-in. */
    private fun effectiveModel(): SpeechModel {
        val chosen = _state.value.speechModel
        return if (speechModels.isInstalled(chosen)) chosen else SpeechModelCatalog.MOONSHINE_TINY
    }

    /** Speech thread. Builds the recognizer for the effective model; falls back to the built-in one. */
    private fun loadRecognizer(): TextRecognizer {
        val model = effectiveModel()
        val language = _state.value.speechLanguage
        return try {
            val recognizer = TextRecognizer.create(model, context.assets, speechModels.dir(model), language)
            (if (model.fromSystem) withFallback(recognizer, language) else recognizer).also {
                loadedLanguage = language
                _state.update { it.copy(activeSpeechModel = model, speechFallback = null) }
            }
        } catch (e: Exception) {
            if (model.builtIn) throw e
            Log.e(TAG, "Couldn't load ${model.id}", e)
            _state.update {
                it.copy(message = "Couldn't load ${model.displayName} (${e.message}); using ${SpeechModelCatalog.MOONSHINE_TINY.displayName}")
            }
            val fallback = SpeechModelCatalog.MOONSHINE_TINY
            TextRecognizer.create(fallback, context.assets, speechModels.dir(fallback), language).also {
                _state.update { it.copy(activeSpeechModel = fallback, speechFallback = null) }
            }
        }
    }

    /** Android can refuse its model at any time, so an ordinary one stands by: Nemotron if downloaded. */
    private fun withFallback(primary: TextRecognizer, language: SpeechLanguage): TextRecognizer {
        val standIn = SpeechModelCatalog.NEMOTRON_3_5.takeIf(speechModels::isInstalled) ?: SpeechModelCatalog.MOONSHINE_TINY
        return FallbackRecognizer(
            primary,
            onFallback = { reason ->
                if (reason != null) Log.w(TAG, "${primary.modelId} refused; using ${standIn.id}", reason)
                _state.update { it.copy(speechFallback = standIn.takeIf { reason != null }) }
            },
        ) { TextRecognizer.create(standIn, context.assets, speechModels.dir(standIn), language) }
    }

    /** Speech thread. Swaps the transcriber's recognizer if the effective model or language changed. */
    private fun ensureRecognizer(engine: LocalTranscriber) {
        val model = effectiveModel()
        val current = engine.recognizer
        if (current.modelId == model.id && (model.builtIn || loadedLanguage == _state.value.speechLanguage)) return
        _state.update { it.copy(loadingModels = true) }
        try {
            // The old model is closed first: two large ones don't fit in memory together.
            engine.replaceRecognizer(::loadRecognizer)
        } finally {
            _state.update { it.copy(loadingModels = false) }
        }
    }

    /** Applies a model/language change to a transcriber that already exists; pump() handles the rest. */
    private fun applyRecognizer() {
        scope.launch(speechThread) {
            try {
                transcriber?.let(::ensureRecognizer)
            } catch (e: Exception) {
                // Even the built-in model failed; the next change or Start tries again.
                Log.e(TAG, "Couldn't load speech models", e)
                _state.update { it.copy(message = "Couldn't load the speech models: ${e.message}") }
            }
        }
    }

    fun giveConsent() {
        prefs.edit { putBoolean(KEY_CONSENT, true) }
        _state.update { it.copy(consentGiven = true) }
    }

    /** Turns on-device cleanup of transcript lines on or off; the original text is always kept. */
    fun setCleanupEnabled(enabled: Boolean) {
        if (_state.value.cleanupEnabled == enabled) return
        prefs.edit { putBoolean(KEY_CLEANUP, enabled) }
        cleanupFailures.clear()
        _state.update { it.copy(cleanupEnabled = enabled) }
    }

    fun downloadLocalModel() = localModels.download()

    fun cancelDownload() = localModels.cancel()

    fun deleteLocalModel() {
        localModels.delete()
        _state.update { it.copy(summary = null, summaryLabel = null) }
    }

    /** Must be called while the app is visible (it starts the microphone foreground service). */
    fun start() {
        val s = _state.value
        if (s.transcribing || !s.consentGiven) return
        if (!listen.setCaptureEnabled(true)) {
            _state.update { it.copy(message = listen.state.value.message ?: "Couldn't open the microphone") }
            return
        }
        // Drop audio captured before this session (e.g. a previous one's tail).
        val discard = FloatArray(READ_BLOCK)
        while (AudioEngine.readCapture(discard) > 0) Unit

        _state.update { it.copy(transcribing = true, loadingModels = transcriber == null, message = null) }
        pumpJob = scope.launch { pump() }
        summaryJob = scope.launch {
            while (isActive) {
                delay(SUMMARY_INTERVAL_MS)
                // Its own job: Stop cancels this timer, not a summary that is being written.
                scope.launch { summarizeIfChanged() }
            }
        }
    }

    fun stop() {
        if (!_state.value.transcribing) return
        listen.setCaptureEnabled(false)
        stopPipeline()
    }

    fun clearTranscript() {
        transcript.clear()
        transcriptVersion++
        _state.update { it.copy(summary = null, summaryLabel = null) }
        publish()
    }

    fun renameSpeaker(label: String, name: String) {
        registry.rename(label, name)
        transcriptVersion++
        publish()
    }

    fun mergeSpeakers(from: String, into: String) {
        val (source, target) = registry.merge(from, into) ?: return
        scope.launch(speechThread) { transcriber?.clusterer?.merge(source, target) }
        transcriptVersion++
        publish()
    }

    /** Stops recording; the utterance in progress is still transcribed, then a final summary. */
    private fun stopPipeline() {
        val pump = pumpJob
        pumpJob = null
        pump?.cancel()  // pump() flushes the last utterance in `finally`
        summaryJob?.cancel()
        summaryJob = null
        _state.update {
            it.copy(
                transcribing = false, loadingModels = false, speechActive = false,
                micLevel = 0f, micSilent = false, audioDropped = false,
            )
        }
        scope.launch {
            pump?.join()
            // A periodic summary may be in flight; the final one must cover the last lines too.
            _state.first { !it.summarizing }
            summarizeIfChanged()
        }
    }

    private suspend fun pump() {
        val engine = try {
            withContext(speechThread) {
                (transcriber ?: LocalTranscriber(context.assets, loadRecognizer()).also { transcriber = it })
                    .also(::ensureRecognizer)
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Log.e(TAG, "Couldn't load speech models", e)
            _state.update { it.copy(loadingModels = false, message = "Couldn't load the speech models: ${e.message}") }
            stop()
            return
        }
        _state.update { it.copy(loadingModels = false) }

        // The transcriber is reused across sessions, so its sample positions keep counting;
        // anchor this session's wall clock to the count at the start.
        val sessionStartMs = System.currentTimeMillis()
        val sessionStartSample = withContext(speechThread) { engine.startSession() }
        fun add(utterances: List<LocalUtterance>) {
            if (utterances.isEmpty()) return
            for (u in utterances) {
                transcript.add(
                    speaker = u.speaker,
                    text = u.text,
                    startMs = sessionStartMs + (u.startSample - sessionStartSample) * 1000 / LocalTranscriber.SAMPLE_RATE,
                    endMs = sessionStartMs + (u.endSample - sessionStartSample) * 1000 / LocalTranscriber.SAMPLE_RATE,
                )
            }
            transcriptVersion++
            publish()
        }

        // Reading the microphone and decoding are decoupled: the reader never waits on a
        // model, so a slow decode (large models, the emulator) can't overflow the native
        // capture FIFO. The queue is unbounded; the decoder catches up between utterances.
        val chunks = Channel<FloatArray>(Channel.UNLIMITED)
        val decoder = scope.launch(speechThread) {
            for (chunk in chunks) {
                val done = try {
                    engine.accept(chunk)
                } catch (e: Exception) {
                    Log.e(TAG, "Speech decoding failed", e)
                    _state.update { it.copy(message = "Speech recognition failed: ${e.message}") }
                    emptyList()
                }
                if (done.isNotEmpty()) withContext(Dispatchers.Main.immediate) { add(done) }
            }
        }

        val readBuffer = FloatArray(READ_BLOCK)
        var resampler: Resampler? = null
        var lastSoundMs = sessionStartMs
        val droppedBefore = AudioEngine.captureDropped
        try {
            while (true) {
                var peak = 0f
                withContext(Dispatchers.Default) {
                    while (true) {
                        val rate = AudioEngine.captureSampleRate
                        if (rate <= 0) break  // stream not open yet: leave the samples in the FIFO
                        val count = AudioEngine.readCapture(readBuffer)
                        if (count <= 0) break
                        for (i in 0 until count) peak = maxOf(peak, abs(readBuffer[i]))
                        if (resampler?.inputRate != rate) resampler = Resampler(rate, LocalTranscriber.SAMPLE_RATE)
                        chunks.trySend(resampler!!.process(readBuffer, count))
                    }
                }
                val now = System.currentTimeMillis()
                if (peak > SILENCE_PEAK) lastSoundMs = now
                _state.update {
                    it.copy(
                        speechActive = engine.isSpeechDetected,
                        micLevel = peak,
                        micSilent = now - lastSoundMs > SILENT_AFTER_MS,
                        audioDropped = AudioEngine.captureDropped > droppedBefore,
                    )
                }
                delay(PUMP_INTERVAL_MS)
            }
        } finally {
            chunks.close()
            withContext(NonCancellable) {
                decoder.join()  // everything read so far is decoded before the flush
                val last = try {
                    withContext(speechThread) { engine.flush() }
                } catch (e: Exception) {
                    Log.e(TAG, "Speech decoding failed", e)
                    emptyList()
                }
                add(last)
            }
        }
    }

    private suspend fun summarizeIfChanged() {
        val s = _state.value
        if (s.localModel != LocalModelState.Ready) return
        if (summarizedVersion == transcriptVersion || s.summarizing) return
        val text = transcript.toPromptText(registry)
        if (text.isBlank()) return
        val version = transcriptVersion
        _state.update { it.copy(summarizing = true) }
        try {
            val (label, summary) = localAi.withLock {
                // Looked up under the lock: the model may have been deleted while waiting.
                val summarizer = localModels.summarizer() ?: return
                summarizer.label to summarizer.summarize(text, System.currentTimeMillis())
            }
            summarizedVersion = version
            // A success supersedes an earlier summary error; leave other messages alone.
            _state.update {
                it.copy(
                    summary = summary,
                    summaryLabel = label,
                    message = it.message?.takeUnless { m -> m.startsWith(SUMMARY_ERROR) },
                )
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Log.w(TAG, "Summary failed", e)
            val reason = when (e) {
                is LiteRtLmJniException -> "the on-device model failed (${e.message})"
                else -> e.message
            }
            _state.update { it.copy(message = "$SUMMARY_ERROR$reason") }
        } finally {
            _state.update { it.copy(summarizing = false) }
        }
    }

    /**
     * Runs for the life of the app, tidying one line at a time, newest first so that live
     * lines win over a backlog. It only works while a screen is showing the state: Gemini
     * Nano refuses background requests, and nobody is reading then anyway.
     */
    private suspend fun cleanLines() {
        while (true) {
            _state.first { nextToClean(it) != null }
            _state.subscriptionCount.first { it > 0 }
            val failed = localAi.withLock {
                // Both may have changed while waiting for a summary to finish.
                val line = nextToClean(_state.value) ?: return@withLock false
                val cleaner = localModels.cleaner() ?: return@withLock false
                val english = _state.value.speechLanguage == SpeechLanguage.ENGLISH
                try {
                    val cleaned = TranscriptCleanup.accept(line.text, cleaner.clean(line.text), english)
                    cleanupDone += line.id
                    if (cleaned != null && cleaned != line.text) {
                        transcript.setCleaned(line.id, cleaned)
                        publish()
                    }
                    false
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    Log.w(TAG, "Cleanup failed", e)
                    cleanupFailures.merge(line.id, 1, Int::plus)
                    true
                }
            }
            // Busy, over quota or just sent to the background: the original stays visible.
            delay(if (failed) CLEANUP_RETRY_MS else CLEANUP_PAUSE_MS)
        }
    }

    private fun nextToClean(s: ConversationUiState): TranscriptLine? {
        if (!s.cleanupEnabled || s.localModel != LocalModelState.Ready) return null
        return s.lines.lastOrNull {
            it.id !in cleanupDone && (cleanupFailures[it.id] ?: 0) < MAX_CLEANUP_FAILURES
        }
    }

    private fun publish() {
        if (transcript.prune(System.currentTimeMillis())) transcriptVersion++
        val lines = transcript.all
        if (cleanupDone.size + cleanupFailures.size > lines.size) {  // forget lines that are gone
            val ids = lines.mapTo(HashSet()) { it.id }
            cleanupDone.retainAll(ids)
            cleanupFailures.keys.retainAll(ids)
        }
        val speakers = lines.map { it.speaker }.distinct().associateWith { label ->
            registry.speaker(label).let { SpeakerInfo(it.label, it.name, it.colorIndex) }
        }
        _state.update { it.copy(lines = lines, speakers = speakers) }
    }

    companion object {
        private const val TAG = "Transcription"
        private const val KEY_CONSENT = "transcribe_consent_local"
        private const val KEY_SPEECH_MODEL = "speech_model"
        private const val KEY_SPEECH_LANGUAGE = "speech_language"
        private const val KEY_CLEANUP = "clean_transcript"
        private const val MAX_CLEANUP_FAILURES = 3
        private const val CLEANUP_RETRY_MS = 10_000L
        /** Lets a waiting summary take its turn between lines. */
        private const val CLEANUP_PAUSE_MS = 50L
        private const val READ_BLOCK = 4096
        private const val PUMP_INTERVAL_MS = 200L
        /** -54 dBFS: below this the microphone is treated as delivering nothing. */
        private const val SILENCE_PEAK = 0.002f
        private const val SILENT_AFTER_MS = 5_000L
        private const val SUMMARY_INTERVAL_MS = 60_000L
        private const val SUMMARY_ERROR = "Summary: "
        /** transcriptVersion starts at 0 and only grows, so this forces the next summary. */
        private const val NEVER_SUMMARIZED = -1

        // Holds only the application context, so this can't leak an activity.
        @SuppressLint("StaticFieldLeak")
        @Volatile private var instance: TranscriptionController? = null

        fun get(context: Context): TranscriptionController = instance ?: synchronized(this) {
            instance ?: TranscriptionController(context.applicationContext).also { instance = it }
        }
    }
}
