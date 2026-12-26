import Foundation
import SherpaOnnxC

// Thin owners for the sherpa-onnx C objects this app uses. None is thread-safe.

struct SpeechLibraryError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Keeps C copies of strings alive for as long as a config struct needs them.
private final class CStrings {
    private var pointers: [UnsafeMutablePointer<CChar>] = []

    func callAsFunction(_ string: String) -> UnsafePointer<CChar> {
        let copy = strdup(string)!
        pointers.append(copy)
        return UnsafePointer(copy)
    }

    func callAsFunction(_ url: URL) -> UnsafePointer<CChar> {
        self(url.path(percentEncoded: false))
    }

    deinit { pointers.forEach { free($0) } }
}

/// sherpa-onnx ends the process when a model file is missing, so check first.
private func require(_ files: URL...) throws {
    for file in files where !FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
        throw SpeechLibraryError("\(file.lastPathComponent) is missing")
    }
}

let speechSampleRate = 16_000

final class VoiceActivityDetector {
    static let windowSize = 512
    private let handle: OpaquePointer

    struct Segment {
        let start: Int
        let samples: [Float]
    }

    init(model: URL, threshold: Float, minSilence: Float, minSpeech: Float, maxSpeech: Float) throws {
        try require(model)
        let c = CStrings()
        var config = SherpaOnnxVadModelConfig()
        config.silero_vad.model = c(model)
        config.silero_vad.threshold = threshold
        config.silero_vad.min_silence_duration = minSilence
        config.silero_vad.min_speech_duration = minSpeech
        config.silero_vad.max_speech_duration = maxSpeech
        config.silero_vad.window_size = Int32(Self.windowSize)
        config.sample_rate = Int32(speechSampleRate)
        config.num_threads = 1
        config.provider = c("cpu")
        let created = withExtendedLifetime(c) { SherpaOnnxCreateVoiceActivityDetector(&config, 60) }
        guard let created else { throw SpeechLibraryError("Couldn't load the voice activity detector") }
        handle = created
    }

    deinit { SherpaOnnxDestroyVoiceActivityDetector(handle) }

    /// `window` must hold exactly `windowSize` samples.
    func accept(_ window: [Float]) {
        SherpaOnnxVoiceActivityDetectorAcceptWaveform(handle, window, Int32(window.count))
    }

    var isSpeechDetected: Bool { SherpaOnnxVoiceActivityDetectorDetected(handle) != 0 }

    func flush() { SherpaOnnxVoiceActivityDetectorFlush(handle) }

    /// The next finished segment, if any.
    func next() -> Segment? {
        guard SherpaOnnxVoiceActivityDetectorEmpty(handle) == 0,
              let front = SherpaOnnxVoiceActivityDetectorFront(handle) else { return nil }
        defer {
            SherpaOnnxDestroySpeechSegment(front)
            SherpaOnnxVoiceActivityDetectorPop(handle)
        }
        let samples = Array(UnsafeBufferPointer(start: front.pointee.samples, count: Int(front.pointee.n)))
        return Segment(start: Int(front.pointee.start), samples: samples)
    }
}

final class SpeakerEmbedder {
    private let handle: OpaquePointer

    init(model: URL) throws {
        try require(model)
        let c = CStrings()
        var config = SherpaOnnxSpeakerEmbeddingExtractorConfig()
        config.model = c(model)
        config.num_threads = 2
        config.provider = c("cpu")
        let created = withExtendedLifetime(c) { SherpaOnnxCreateSpeakerEmbeddingExtractor(&config) }
        guard let created else { throw SpeechLibraryError("Couldn't load the speaker model") }
        handle = created
    }

    deinit { SherpaOnnxDestroySpeakerEmbeddingExtractor(handle) }

    /// The voice's fingerprint, or nil if there is too little audio.
    func embedding(of samples: [Float]) -> [Float]? {
        guard let stream = SherpaOnnxSpeakerEmbeddingExtractorCreateStream(handle) else { return nil }
        defer { SherpaOnnxDestroyOnlineStream(stream) }
        SherpaOnnxOnlineStreamAcceptWaveform(stream, Int32(speechSampleRate), samples, Int32(samples.count))
        SherpaOnnxOnlineStreamInputFinished(stream)
        guard SherpaOnnxSpeakerEmbeddingExtractorIsReady(handle, stream) != 0,
              let values = SherpaOnnxSpeakerEmbeddingExtractorComputeEmbedding(handle, stream) else { return nil }
        defer { SherpaOnnxSpeakerEmbeddingExtractorDestroyEmbedding(values) }
        let count = Int(SherpaOnnxSpeakerEmbeddingExtractorDim(handle))
        return Array(UnsafeBufferPointer(start: values, count: count))
    }
}

/// Decodes whole utterances (Moonshine, Whisper).
final class OfflineRecognizer {
    enum Model {
        case moonshine(encoder: URL, decoder: URL)
        /// An empty language detects it per utterance.
        case whisper(encoder: URL, decoder: URL, language: String)
    }

    private let handle: OpaquePointer

    init(_ model: Model, tokens: URL, threads: Int) throws {
        let c = CStrings()
        var config = SherpaOnnxOfflineRecognizerConfig()
        config.feat_config.sample_rate = Int32(speechSampleRate)
        config.feat_config.feature_dim = 80
        config.decoding_method = c("greedy_search")
        config.max_active_paths = 4
        config.model_config.tokens = c(tokens)
        config.model_config.num_threads = Int32(threads)
        config.model_config.provider = c("cpu")
        switch model {
        case .moonshine(let encoder, let decoder):
            try require(encoder, decoder, tokens)
            config.model_config.moonshine.encoder = c(encoder)
            config.model_config.moonshine.merged_decoder = c(decoder)
        case .whisper(let encoder, let decoder, let language):
            try require(encoder, decoder, tokens)
            config.model_config.whisper.encoder = c(encoder)
            config.model_config.whisper.decoder = c(decoder)
            config.model_config.whisper.language = c(language)
            config.model_config.whisper.task = c("transcribe")
            config.model_config.whisper.tail_paddings = 1000  // the Kotlin API's default
        }
        let created = withExtendedLifetime(c) { SherpaOnnxCreateOfflineRecognizer(&config) }
        guard let created else { throw SpeechLibraryError("The speech model couldn't be loaded") }
        handle = created
    }

    deinit { SherpaOnnxDestroyOfflineRecognizer(handle) }

    func decode(_ samples: [Float]) -> String {
        guard let stream = SherpaOnnxCreateOfflineStream(handle) else { return "" }
        defer { SherpaOnnxDestroyOfflineStream(stream) }
        SherpaOnnxAcceptWaveformOffline(stream, Int32(speechSampleRate), samples, Int32(samples.count))
        SherpaOnnxDecodeOfflineStream(handle, stream)
        guard let result = SherpaOnnxGetOfflineStreamResult(stream) else { return "" }
        defer { SherpaOnnxDestroyOfflineRecognizerResult(result) }
        return result.pointee.text.map { String(cString: $0) } ?? ""
    }
}

/// A streaming transducer (Nemotron), used here one utterance at a time.
final class OnlineTransducer {
    private let handle: OpaquePointer

    init(encoder: URL, decoder: URL, joiner: URL, tokens: URL, threads: Int) throws {
        try require(encoder, decoder, joiner, tokens)
        let c = CStrings()
        var config = SherpaOnnxOnlineRecognizerConfig()
        config.feat_config.sample_rate = Int32(speechSampleRate)
        config.feat_config.feature_dim = 80
        config.decoding_method = c("greedy_search")
        config.max_active_paths = 4
        config.enable_endpoint = 0  // the VAD already decides where utterances end
        config.model_config.transducer.encoder = c(encoder)
        config.model_config.transducer.decoder = c(decoder)
        config.model_config.transducer.joiner = c(joiner)
        config.model_config.tokens = c(tokens)
        config.model_config.num_threads = Int32(threads)
        config.model_config.provider = c("cpu")
        let created = withExtendedLifetime(c) { SherpaOnnxCreateOnlineRecognizer(&config) }
        guard let created else { throw SpeechLibraryError("The speech model couldn't be loaded") }
        handle = created
    }

    deinit { SherpaOnnxDestroyOnlineRecognizer(handle) }

    /// Decodes the pieces as one utterance.
    func decode(_ pieces: [[Float]], language: String) -> String {
        guard let stream = SherpaOnnxCreateOnlineStream(handle) else { return "" }
        defer { SherpaOnnxDestroyOnlineStream(stream) }
        SherpaOnnxOnlineStreamSetOption(stream, "language", language)
        for piece in pieces {
            SherpaOnnxOnlineStreamAcceptWaveform(stream, Int32(speechSampleRate), piece, Int32(piece.count))
        }
        SherpaOnnxOnlineStreamInputFinished(stream)
        while SherpaOnnxIsOnlineStreamReady(handle, stream) != 0 {
            SherpaOnnxDecodeOnlineStream(handle, stream)
        }
        guard let result = SherpaOnnxGetOnlineStreamResult(handle, stream) else { return "" }
        defer { SherpaOnnxDestroyOnlineRecognizerResult(result) }
        return result.pointee.text.map { String(cString: $0) } ?? ""
    }
}
