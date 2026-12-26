import AviFoneCore
import Foundation
import os
import Synchronization

/// The on-device speech stack. The native objects aren't thread-safe and block for long, so
/// everything runs on this actor's own serial queue instead of Swift's shared thread pool.
public actor SpeechService {
    /// Which recognizer should be running.
    public struct Configuration: Equatable, Sendable {
        public var model: SpeechModel
        public var language: SpeechLanguage
        /// Takes over while iOS refuses to run a system model.
        public var standIn: SpeechModel

        public init(model: SpeechModel, language: SpeechLanguage, standIn: SpeechModel = SpeechModelCatalog.moonshineTiny) {
            self.model = model
            self.language = language
            self.standIn = standIn
        }
    }

    /// What was actually loaded.
    public struct Loaded: Sendable {
        public let model: SpeechModel
        /// Set when the wanted model couldn't be loaded and the bundled one is used instead.
        public let problem: String?
    }

    private static let log = Logger(subsystem: "AviFone", category: "Speech")

    private let queue = DispatchSerialQueue(label: "local-speech", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let files: SpeechModelFiles
    private let onStandIn: @Sendable (SpeechModel?) -> Void
    /// Kept across sessions, so its sample positions keep counting.
    private var transcriber: LocalTranscriber?
    private var loaded: (configuration: Configuration, result: Loaded)?
    private nonisolated let speaking = Atomic(false)

    /// `onStandIn` reports the model that took over from a system model, or nil when that works again.
    public init(files: SpeechModelFiles, onStandIn: @escaping @Sendable (SpeechModel?) -> Void = { _ in }) {
        self.files = files
        self.onStandIn = onStandIn
    }

    /// Someone is talking right now. Safe to read from anywhere without waiting for a decode.
    public nonisolated var isSpeechDetected: Bool { speaking.load(ordering: .relaxed) }

    /// Loads or swaps the recognizer if needed. Falls back to the bundled model; throws only when
    /// even that fails.
    @discardableResult
    public func prepare(_ configuration: Configuration) throws -> Loaded {
        if let loaded, transcriber?.recognizer != nil, loaded.configuration == configuration { return loaded.result }
        loaded = nil
        // Free the old model first: two large ones don't fit in memory together.
        transcriber?.recognizer = nil
        let (recognizer, problem) = try load(configuration)
        if let transcriber {
            transcriber.recognizer = recognizer
        } else {
            transcriber = try LocalTranscriber(bundledModels: files.bundled, recognizer: recognizer)
        }
        let result = Loaded(model: problem == nil ? configuration.model : SpeechModelCatalog.moonshineTiny, problem: problem)
        loaded = (configuration, result)
        return result
    }

    private func load(_ configuration: Configuration) throws -> (any TextRecognizer, problem: String?) {
        do {
            return (try recognizer(for: configuration), nil)
        } catch where !configuration.model.isBundled {
            Self.log.error("Couldn't load \(configuration.model.id): \(error)")
            let bundled = SpeechModelCatalog.moonshineTiny
            return (
                try makeRecognizer(bundled, files: files, language: configuration.language),
                "Couldn't load \(configuration.model.displayName) (\(error.localizedDescription)); using \(bundled.displayName)"
            )
        }
    }

    /// Like `prepare`, but only if something was loaded before; otherwise the next session does it.
    public func update(_ configuration: Configuration) throws -> Loaded? {
        transcriber == nil ? nil : try prepare(configuration)
    }

    private func recognizer(for configuration: Configuration) throws -> any TextRecognizer {
        let primary = try makeRecognizer(configuration.model, files: files, language: configuration.language)
        guard configuration.model.isSystem else { return primary }
        let (files, onStandIn, standIn) = (files, onStandIn, configuration.standIn)
        onStandIn(nil)
        return FallbackRecognizer(primary, onFallback: { reason in
            if let reason { Self.log.warning("\(configuration.model.id) refused, using \(standIn.id): \(reason)") }
            onStandIn(reason == nil ? nil : standIn)
        }, makeFallback: {
            try makeRecognizer(standIn, files: files, language: configuration.language)
        })
    }

    /// The running sample position that the new session's timestamps count from.
    public func startSession() -> Int { transcriber?.startSession() ?? 0 }

    /// Feeds 16 kHz mono audio; returns any utterances that finished.
    public func accept(_ samples: [Float]) throws -> [Utterance] {
        defer { speaking.store(transcriber?.isSpeechDetected ?? false, ordering: .relaxed) }
        return try transcriber?.accept(samples) ?? []
    }

    /// Ends the session: finishes whatever utterance is in progress.
    public func flush() throws -> [Utterance] {
        defer { speaking.store(false, ordering: .relaxed) }
        return try transcriber?.flush() ?? []
    }

    /// Two labels turned out to be one person.
    public func mergeSpeakers(_ from: String, into: String) {
        transcriber?.clusterer.merge(from, into: into)
    }
}

/// Audio fed to `SpeechService` must have this sample rate.
public let speechInputRate = Double(speechSampleRate)
