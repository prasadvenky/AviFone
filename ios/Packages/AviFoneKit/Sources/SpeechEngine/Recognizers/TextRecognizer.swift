import AviFoneCore
import Foundation

/// Turns one utterance (16 kHz mono, already cut by the VAD) into text. Not thread-safe:
/// `SpeechService` calls it from one queue only. Loading can take seconds for the larger models.
protocol TextRecognizer: AnyObject {
    /// The catalogue id of the model behind this recognizer.
    var modelID: String { get }

    /// Audio from just before the VAD's cut that should be prepended to each segment. Whisper
    /// gains from it; Moonshine does worse with it.
    var preRollSeconds: Double { get }

    /// Longest segment this model decodes correctly; longer ones are decoded in pieces.
    var maxSegmentSeconds: Double { get }

    /// Text for the segment; "" when nothing was recognized.
    func transcribe(_ samples: [Float]) throws -> String
}

/// Where the model files are.
public struct SpeechModelFiles: Sendable {
    /// The app's bundled models (VAD, SpeakerNet, Moonshine).
    public let bundled: URL
    /// Holds one directory per downloaded model, named after its id.
    public let downloaded: URL

    public init(bundled: URL, downloaded: URL) {
        self.bundled = bundled
        self.downloaded = downloaded
    }

    func directory(for model: SpeechModel) -> URL {
        downloaded.appending(path: model.id, directoryHint: .isDirectory)
    }
}

func makeRecognizer(_ model: SpeechModel, files: SpeechModelFiles, language: SpeechLanguage) throws -> any TextRecognizer {
    switch model.kind {
    case .moonshine: try MoonshineRecognizer(modelID: model.id, directory: files.bundled.appending(path: "moonshine"))
    case .whisper: try WhisperRecognizer(modelID: model.id, directory: files.directory(for: model), language: language)
    case .nemotron: try NemotronRecognizer(modelID: model.id, directory: files.directory(for: model), language: language)
    case .apple: AppleSpeechRecognizer(modelID: model.id, language: language)
    }
}

/// Threads for the big models: enough to be fast without starving the audio path.
private let bigModelThreads = min(max(ProcessInfo.processInfo.activeProcessorCount, 2), 4)

/// Moonshine tiny English v2, bundled with the app.
final class MoonshineRecognizer: TextRecognizer {
    let modelID: String
    let preRollSeconds = 0.0
    /// sherpa-onnx 1.13.8 returns nothing beyond ~9.2 s (see `LocalTranscriber`), and 8-9 s
    /// segments already decode worse whole than in two halves.
    let maxSegmentSeconds = LocalTranscriber.maxSegmentSeconds
    private let recognizer: OfflineRecognizer

    init(modelID: String, directory: URL) throws {
        self.modelID = modelID
        recognizer = try OfflineRecognizer(
            .moonshine(
                encoder: directory.appending(path: "encoder_model.ort"),
                decoder: directory.appending(path: "decoder_model_merged.ort")),
            tokens: directory.appending(path: "tokens.txt"), threads: 2)
    }

    func transcribe(_ samples: [Float]) -> String { recognizer.decode(samples) }
}

/// Whisper (small or large-v3-turbo), int8.
final class WhisperRecognizer: TextRecognizer {
    let modelID: String
    /// 0.5 s cut the word error rate from 8.8 % to 6.9 % on the synthetic set.
    let preRollSeconds = 0.5
    let maxSegmentSeconds = 28.0  // Whisper's window is 30 s
    private let recognizer: OfflineRecognizer

    init(modelID: String, directory: URL, language: SpeechLanguage) throws {
        self.modelID = modelID
        recognizer = try OfflineRecognizer(
            .whisper(
                encoder: directory.appending(path: "encoder.int8.onnx"),
                decoder: directory.appending(path: "decoder.int8.onnx"),
                language: language == .automatic ? "" : language.code),
            tokens: directory.appending(path: "tokens.txt"), threads: bigModelThreads)
    }

    func transcribe(_ samples: [Float]) -> String { recognizer.decode(samples) }
}

/// NVIDIA Nemotron 3.5 streaming transducer, used one utterance at a time: the stream gets the
/// whole segment plus a tail of silence so the last 560 ms chunk is decoded, then is discarded.
final class NemotronRecognizer: TextRecognizer {
    let modelID: String
    /// With the silent lead-in below, real pre-roll added nothing.
    let preRollSeconds = 0.0
    let maxSegmentSeconds = 60.0
    private let recognizer: OnlineTransducer
    private let language: SpeechLanguage
    /// Silence before the segment: the streaming encoder needs warm-up or it drops the first
    /// word. On the synthetic set the word error rate was 11.1 % without and 6.1 % with it.
    private let lead = [Float](repeating: 0, count: speechSampleRate)
    /// Longer than one 560 ms chunk plus the encoder's right context.
    private let tail = [Float](repeating: 0, count: speechSampleRate * 8 / 10)

    init(modelID: String, directory: URL, language: SpeechLanguage) throws {
        self.modelID = modelID
        self.language = language
        recognizer = try OnlineTransducer(
            encoder: directory.appending(path: "encoder.int8.onnx"),
            decoder: directory.appending(path: "decoder.int8.onnx"),
            joiner: directory.appending(path: "joiner.int8.onnx"),
            tokens: directory.appending(path: "tokens.txt"), threads: bigModelThreads)
    }

    func transcribe(_ samples: [Float]) -> String {
        recognizer.decode([lead, samples, tail], language: language.code)  // "auto" detects per utterance
    }
}
