import AviFoneCore
import Foundation
import LocalAI
import Observation
import os
import SpeechEngine
import UIKit

/// App-wide owner of the conversation session:
///
///     microphone -> resample to 16 kHz -> SpeechService (voice activity, text, speaker labels)
///                -> 15-minute Transcript -> summary by a model on this device
///
/// Audio and text never leave the device; the network is only used to download models. The
/// transcript is kept in memory only. On disk: the consent flag, the settings, the models.
@MainActor
@Observable
final class TranscriptionController {
    // MARK: State

    private(set) var isTranscribing = false
    /// A speech model is being loaded.
    private(set) var isLoadingModels = false
    /// Someone is talking right now.
    private(set) var isSpeechActive = false
    /// Peak microphone level over the last fraction of a second, 0...1 linear.
    private(set) var microphoneLevel: Float = 0
    /// The microphone has delivered nothing but silence for several seconds.
    private(set) var isMicrophoneSilent = false
    /// Audio was lost during this session because the phone didn't keep up.
    private(set) var hasDroppedAudio = false

    private(set) var lines: [TranscriptLine] = []
    /// Every label used in `lines` (including merged ones) -> who it is now.
    private(set) var speakers: [String: Speaker] = [:]

    private(set) var summary: ConversationSummary?
    /// Which model wrote `summary`.
    private(set) var summaryAuthor: String?
    private(set) var isSummarizing = false
    private(set) var message: String?

    /// The model actually loaded: the bundled one until the chosen model is downloaded.
    private(set) var activeSpeechModel: SpeechModel?
    /// The model standing in while iOS refuses to run `activeSpeechModel`.
    private(set) var standInModel: SpeechModel?

    let speechModels: SpeechModelManager
    let localModels: LocalModelManager

    // MARK: Settings

    private(set) var hasConsent: Bool
    /// The chosen model; it may not be downloaded yet. A change takes effect with the next utterance.
    var speechModel: SpeechModel {
        didSet {
            guard speechModel != oldValue else { return }
            defaults.set(speechModel.id, forKey: Key.speechModel)
            applyRecognizer()
        }
    }
    var speechLanguage: SpeechLanguage {
        didSet {
            guard speechLanguage != oldValue else { return }
            defaults.set(speechLanguage.code, forKey: Key.speechLanguage)
            probeSystemSpeechModel()
            applyRecognizer()
        }
    }
    /// Show transcript lines tidied by the summary model. The original is always kept.
    var isCleanupEnabled: Bool {
        didSet {
            guard isCleanupEnabled != oldValue else { return }
            defaults.set(isCleanupEnabled, forKey: Key.cleanup)
            cleanupFailures = [:]
            cleanUpLines()
        }
    }

    private enum Key {
        static let consent = "transcribe_consent_local"
        static let speechModel = "speech_model"
        static let speechLanguage = "speech_language"
        static let cleanup = "clean_transcript"
    }

    // MARK: Internals

    private static let log = Logger(subsystem: "AviFone", category: "Transcription")
    private static let summaryError = "Summary: "
    /// -54 dBFS: below this the microphone is treated as delivering nothing.
    private static let silencePeak: Float = 0.002

    @ObservationIgnored private let microphone: any Microphone
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var speech: SpeechService!
    @ObservationIgnored private var registry = SpeakerRegistry()
    @ObservationIgnored private var transcript = Transcript()

    @ObservationIgnored private var isStarting = false
    @ObservationIgnored private var isSceneActive = false
    @ObservationIgnored private var session: Task<Void, Never>?
    /// Ends when everything the last session recorded has been transcribed.
    @ObservationIgnored private var decoding: Task<Void, Never>?
    @ObservationIgnored private var summaryTimer: Task<Void, Never>?

    /// Grows with every change to the transcript's text or names.
    @ObservationIgnored private var transcriptVersion = 0
    @ObservationIgnored private var summarizedVersion = 0
    @ObservationIgnored private var lastSummary: Task<Void, Never>?
    /// Grows whenever a summary in progress must no longer be shown.
    @ObservationIgnored private var summaryGeneration = 0

    @ObservationIgnored private var cleanup: Task<Void, Never>?
    /// Lines that need no further cleanup, and failed attempts per line.
    @ObservationIgnored private var cleanupDone: Set<TranscriptLine.ID> = []
    @ObservationIgnored private var cleanupFailures: [TranscriptLine.ID: Int] = [:]

    init(
        microphone: any Microphone, speechModels: SpeechModelManager, localModels: LocalModelManager,
        files: SpeechModelFiles, defaults: UserDefaults = .standard
    ) {
        self.microphone = microphone
        self.speechModels = speechModels
        self.localModels = localModels
        self.defaults = defaults
        hasConsent = defaults.bool(forKey: Key.consent)
        speechModel = SpeechModelCatalog.model(id: defaults.string(forKey: Key.speechModel)) ?? SpeechModelCatalog.default
        speechLanguage = defaults.string(forKey: Key.speechLanguage).flatMap(SpeechLanguage.init) ?? .english
        isCleanupEnabled = defaults.bool(forKey: Key.cleanup)

        speech = SpeechService(files: files) { [weak self] standIn in
            Task { @MainActor in self?.standInModel = standIn }
        }
        microphone.onCaptureLost = { [weak self] in self?.endSession() }
        // A download finished or a model was deleted: the model to use may have changed.
        speechModels.onAvailabilityChange = { [weak self] in self?.applyRecognizer() }
        localModels.onReady = { [weak self] in
            self?.summarizedVersion = -1  // summarize what is already there
            self?.requestSummary()
            self?.cleanUpLines()
        }
    }

    func sceneChanged(isActive: Bool) {
        isSceneActive = isActive
        guard isActive else { return }
        localModels.probe()
        probeSystemSpeechModel()
        cleanUpLines()
    }

    var isDownloading: Bool { speechModels.isDownloading || localModels.state.isBusy }

    // MARK: Session

    func giveConsent() {
        defaults.set(true, forKey: Key.consent)
        hasConsent = true
    }

    func start() async {
        guard hasConsent, !isTranscribing, !isStarting else { return }
        isStarting = true
        defer { isStarting = false }
        _ = microphone.reader.read()  // a previous session's tail
        if let problem = await microphone.startCapture() {
            message = problem
            return
        }
        message = nil
        isTranscribing = true
        session = Task { [weak self] in await self?.runSession() }
        summaryTimer = Task { [weak self] in
            while (try? await Task.sleep(for: .seconds(60))) != nil {
                self?.publish()  // drops lines that got too old
                self?.requestSummary()
            }
        }
    }

    func stop() {
        guard isTranscribing else { return }
        microphone.stopCapture()
        endSession()
    }

    /// Stops recording. Everything already recorded is still transcribed, then summarized.
    private func endSession() {
        guard isTranscribing else { return }
        isTranscribing = false
        let session = session
        session?.cancel()
        self.session = nil
        summaryTimer?.cancel()
        summaryTimer = nil
        isSpeechActive = false
        microphoneLevel = 0
        isMicrophoneSilent = false
        hasDroppedAudio = false

        // With the microphone off, iOS would suspend an app in the background at once.
        let background = UIApplication.shared.beginBackgroundTask(withName: "Finish the transcript")
        Task {
            await session?.value
            await decoding?.value
            requestSummary()
            await lastSummary?.value
            UIApplication.shared.endBackgroundTask(background)
        }
    }

    /// Reads the microphone until cancelled. Reading and decoding are decoupled: the reader never
    /// waits for a model, so a slow decode can't overflow the native buffer, and what is said
    /// while a model loads isn't lost.
    private func runSession() async {
        let (chunks, queue) = AsyncStream.makeStream(of: AudioChunk.self)
        let started = Date.now
        let previous = decoding
        decoding = Task {
            await previous?.value  // the last session may still be catching up
            await decode(chunks, started: started)
        }
        defer { queue.finish() }

        let reader = CaptureReader(microphone.reader)
        let droppedBefore = microphone.reader.droppedSamples
        var lastSound = started
        while true {
            let ending = Task.isCancelled
            let (chunk, peak) = await reader.next()
            if !chunk.samples.isEmpty { queue.yield(chunk) }
            if ending { return }  // the read above fetched the last samples

            if peak > Self.silencePeak { lastSound = .now }
            microphoneLevel = peak
            isMicrophoneSilent = Date.now.timeIntervalSince(lastSound) > 5
            isSpeechActive = speech.isSpeechDetected
            hasDroppedAudio = microphone.reader.droppedSamples > droppedBefore
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    private func decode(_ chunks: AsyncStream<AudioChunk>, started: Date) async {
        isLoadingModels = true
        do {
            show(try await speech.prepare(configuration))
        } catch {
            isLoadingModels = false
            Self.log.error("Couldn't load the speech models: \(error)")
            stop()
            message = "Couldn't load the speech models: \(error.localizedDescription)"
            return
        }
        isLoadingModels = false

        // The sample count keeps running across sessions, so anchor it to this session's start.
        var position = await speech.startSession()
        var clock = SessionClock(sampleRate: speechInputRate, sample: position, date: started)
        for await chunk in chunks {
            clock.received(chunk.samples.count, at: position, by: chunk.recorded)
            position += chunk.samples.count
            do {
                add(try await speech.accept(chunk.samples), clock)
            } catch {
                Self.log.error("Speech decoding failed: \(error)")
                message = "Speech recognition failed: \(error.localizedDescription)"
            }
        }
        do {
            add(try await speech.flush(), clock)
        } catch {
            Self.log.error("Speech decoding failed: \(error)")
        }
    }

    // MARK: Speech model

    /// The chosen model if it is installed, else the bundled one.
    private var configuration: SpeechService.Configuration {
        .init(
            model: speechModels.isInstalled(speechModel) ? speechModel : SpeechModelCatalog.moonshineTiny,
            language: speechLanguage,
            standIn: speechModels.isInstalled(SpeechModelCatalog.nemotron)
                ? SpeechModelCatalog.nemotron : SpeechModelCatalog.moonshineTiny)
    }

    /// Swaps the model of a session that is running, or already loaded one; otherwise the next
    /// start takes care of it.
    private func applyRecognizer() {
        guard activeSpeechModel != nil else { return }
        Task {
            isLoadingModels = true
            defer { isLoadingModels = false }
            do {
                if let loaded = try await speech.update(configuration) { show(loaded) }
            } catch {
                Self.log.error("Couldn't load the speech models: \(error)")
                message = "Couldn't load the speech models: \(error.localizedDescription)"
            }
        }
    }

    private func show(_ loaded: SpeechService.Loaded) {
        activeSpeechModel = loaded.model
        if !loaded.model.isSystem { standInModel = nil }
        if let problem = loaded.problem { message = problem }
    }

    private func probeSystemSpeechModel() {
        let language = speechLanguage
        Task { await speechModels.probeSystemModel(for: language) }
    }

    // MARK: Transcript

    private func add(_ utterances: [Utterance], _ clock: SessionClock) {
        guard !utterances.isEmpty else { return }
        for utterance in utterances {
            transcript.add(
                speaker: utterance.speaker, text: utterance.text,
                start: clock.date(of: utterance.start), end: clock.date(of: utterance.end))
        }
        transcriptVersion += 1
        publish()
    }

    func clearTranscript() {
        transcript.clear()
        transcriptVersion += 1
        discardSummary()
        publish()
    }

    func renameSpeaker(_ label: String, to name: String) {
        registry.rename(label, to: name)
        transcriptVersion += 1
        publish()
    }

    /// `from` turned out to be the same person as `into`.
    func mergeSpeaker(_ from: String, into: String) {
        guard let merged = registry.merge(from, into: into) else { return }
        Task { await speech.mergeSpeakers(merged.source, into: merged.target) }
        transcriptVersion += 1
        publish()
    }

    private func publish() {
        if transcript.prune(now: .now) { transcriptVersion += 1 }
        lines = transcript.lines
        speakers = Dictionary(uniqueKeysWithValues: Set(lines.map(\.speaker)).map { ($0, registry.speaker($0)) })
        let ids = Set(lines.map(\.id))
        cleanupDone.formIntersection(ids)
        cleanupFailures = cleanupFailures.filter { ids.contains($0.key) }
        cleanUpLines()
    }

    // MARK: Summary

    /// Writes a new summary, after the one in progress, if the transcript changed since the last.
    private func requestSummary() {
        let previous = lastSummary
        lastSummary = Task {
            await previous?.value
            await summarize()
        }
    }

    private func summarize() async {
        guard summarizedVersion != transcriptVersion, let model = localModels.textModel() else { return }
        let text = transcript.promptText(speakers: registry)
        guard !text.isEmpty else { return }
        let version = transcriptVersion, generation = summaryGeneration
        isSummarizing = true
        defer { isSummarizing = false }
        do {
            let result = try await model.summarize(text, now: .now)
            guard generation == summaryGeneration else { return }
            summary = result
            summaryAuthor = model.label
            summarizedVersion = version
            // This supersedes an earlier summary error; leave other messages alone.
            if message?.hasPrefix(Self.summaryError) == true { message = nil }
        } catch {
            Self.log.warning("Summary failed: \(error)")
            // iOS limits Apple Intelligence in the background; the next minute tries again.
            if isSceneActive { message = Self.summaryError + error.localizedDescription }
        }
    }

    private func discardSummary() {
        summaryGeneration += 1
        summary = nil
        summaryAuthor = nil
    }

    func deleteLocalModel() {
        localModels.delete()
        discardSummary()
    }

    // MARK: Cleanup

    /// Tidies one line at a time, newest first so that live lines win over a backlog. Only while
    /// the app is on screen: nobody is reading otherwise, and iOS limits background requests.
    private func cleanUpLines() {
        guard cleanup == nil, nextToClean != nil else { return }
        cleanup = Task {
            while let line = nextToClean, let model = localModels.textModel() {
                do {
                    let reply = try await model.clean(line.text)
                    cleanupDone.insert(line.id)
                    let cleaned = TranscriptCleanup.accept(
                        original: line.text, reply: reply, english: speechLanguage == .english)
                    if let cleaned, cleaned != line.text {
                        transcript.setCleaned(cleaned, for: line.id)
                        lines = transcript.lines
                    }
                } catch {
                    Self.log.warning("Cleanup failed: \(error)")
                    cleanupFailures[line.id, default: 0] += 1
                    try? await Task.sleep(for: .seconds(10))
                }
            }
            cleanup = nil
        }
    }

    private var nextToClean: TranscriptLine? {
        guard isCleanupEnabled, isSceneActive, localModels.state == .ready else { return nil }
        return lines.last { !cleanupDone.contains($0.id) && cleanupFailures[$0.id, default: 0] < 3 }
    }
}

/// Audio on its way to the speech models.
private struct AudioChunk: Sendable {
    let samples: [Float]
    /// When the last of the samples had been read.
    let recorded: Date
}

/// Drains the microphone off the main thread and converts to the speech models' sample rate.
private actor CaptureReader {
    private let source: any SampleReader
    private var resampler: Resampler?

    init(_ source: any SampleReader) { self.source = source }

    func next() -> (AudioChunk, peak: Float) {
        let rate = source.sampleRate
        let samples = rate > 0 ? source.read() : []
        if samples.isEmpty { return (AudioChunk(samples: [], recorded: .now), 0) }
        let peak = samples.reduce(0) { max($0, abs($1)) }
        if resampler?.inputRate != rate { resampler = Resampler(inputRate: rate, outputRate: speechInputRate) }
        return (AudioChunk(samples: resampler!.process(samples), recorded: .now), peak)
    }
}
