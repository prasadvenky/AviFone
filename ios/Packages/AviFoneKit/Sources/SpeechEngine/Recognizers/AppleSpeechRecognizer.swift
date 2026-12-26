import AVFAudio
import AviFoneCore
import CoreMedia
import Speech
import Synchronization

/// Apple's on-device speech model (SpeechTranscriber). iOS owns the model files. Each utterance
/// is analyzed on its own. Throws when iOS refuses; `FallbackRecognizer` deals with that.
final class AppleSpeechRecognizer: TextRecognizer {
    let modelID: String
    let preRollSeconds = 0.0
    let maxSegmentSeconds = 28.0
    private let language: SpeechLanguage

    init(modelID: String, language: SpeechLanguage) {
        self.modelID = modelID
        self.language = language
    }

    /// Blocks the speech queue, which exists for exactly that; the work runs elsewhere.
    func transcribe(_ samples: [Float]) throws -> String {
        let box = ResultBox()
        let finished = DispatchSemaphore(value: 0)
        let task = Task.detached(priority: .userInitiated) { [language] in
            let result: Result<String, any Error>
            do {
                result = .success(try await Self.recognize(samples, language: language))
            } catch {
                result = .failure(error)
            }
            box.value.withLock { $0 = result }
            finished.signal()
        }
        guard finished.wait(timeout: .now() + 20) == .success else {
            task.cancel()
            throw SpeechLibraryError("Apple speech took too long")
        }
        return try box.value.withLock { $0 }!.get()
    }

    private final class ResultBox: Sendable {
        let value = Mutex<Result<String, any Error>?>(nil)
    }

    private static func recognize(_ samples: [Float], language: SpeechLanguage) async throws -> String {
        guard let transcriber = await AppleSpeechAssets.transcriber(for: language) else {
            throw SpeechLibraryError("Apple speech doesn't support this language")
        }
        let analyzer = SpeechAnalyzer(
            modules: [transcriber], options: .init(priority: .userInitiated, modelRetention: .processLifetime))
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw SpeechLibraryError("Apple speech isn't ready")
        }
        let input = AnalyzerInput(buffer: try buffer(samples, as: format))

        async let text = transcriber.results.reduce(into: "") { $0 += String($1.text.characters) + " " }
        let (stream, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
        continuation.yield(input)
        continuation.finish()
        if let end = try await analyzer.analyzeSequence(stream) {
            try await analyzer.finalizeAndFinish(through: end)
        } else {
            await analyzer.cancelAndFinishNow()
        }
        return try await text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func buffer(_ samples: [Float], as format: AVAudioFormat) throws -> sending AVAudioPCMBuffer {
        let failure = SpeechLibraryError("Couldn't convert audio for Apple speech")
        guard let source = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: Double(speechSampleRate), channels: 1, interleaved: false),
              let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(samples.count)),
              let converter = AVAudioConverter(from: source, to: format)
        else { throw failure }
        input.frameLength = input.frameCapacity
        samples.withUnsafeBufferPointer { input.floatChannelData![0].update(from: $0.baseAddress!, count: $0.count) }

        let capacity = AVAudioFrameCount(Double(samples.count) * format.sampleRate / source.sampleRate) + 1024
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { throw failure }
        nonisolated(unsafe) var pending: AVAudioPCMBuffer? = input
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            defer { pending = nil }
            status.pointee = pending == nil ? .endOfStream : .haveData
            return pending
        }
        if let error { throw error }
        return output
    }
}

/// Availability and download of Apple's speech model. There is no language detection, so
/// "automatic" means English.
public enum AppleSpeechAssets {
    static func transcriber(for language: SpeechLanguage) async -> SpeechTranscriber? {
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(
                equivalentTo: Locale(identifier: language == .hindi ? "hi-IN" : "en-US"))
        else { return nil }
        return SpeechTranscriber(locale: locale, preset: .transcription)
    }

    /// Nil when this device doesn't have the model for the language at all.
    public static func state(for language: SpeechLanguage) async -> ModelState? {
        guard let transcriber = await transcriber(for: language) else { return nil }
        return switch await AssetInventory.status(forModules: [transcriber]) {
        case .installed: .ready
        case .supported, .downloading: .notDownloaded(resumeBytes: 0, totalBytes: nil)
        case .unsupported: nil
        @unknown default: nil
        }
    }

    /// Asks iOS to download the model. `onProgress` gets the fraction done.
    @concurrent
    public static func download(for language: SpeechLanguage, onProgress: @escaping @Sendable (Double) -> Void) async throws {
        guard let transcriber = await transcriber(for: language) else {
            throw SpeechLibraryError("Apple speech isn't available for this language")
        }
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) else {
            return  // already installed
        }
        let progress = request.progress
        let observation = progress.observe(\.fractionCompleted) { progress, _ in onProgress(progress.fractionCompleted) }
        defer { observation.invalidate() }
        try await withTaskCancellationHandler {
            try await request.downloadAndInstall()
        } onCancel: {
            progress.cancel()
        }
    }
}
