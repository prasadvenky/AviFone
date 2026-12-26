import AviFoneCore
import Foundation
import os

/// One finished utterance. Sample positions are on the transcriber's running 16 kHz count.
public struct Utterance: Equatable, Sendable {
    public let speaker: String
    public let text: String
    public let start: Int
    public let end: Int
}

/// On-device speech-to-text with speaker labels (sherpa-onnx):
///
///     16 kHz audio -> Silero VAD (cuts utterances at pauses)
///                  -> TextRecognizer (text)  +  NeMo SpeakerNet (voice embedding)
///                  -> SpeakerClusterer (S1...S4)
///
/// Not thread-safe; `SpeechService` owns it.
final class LocalTranscriber {
    /// Utterance length the VAD aims for; recognizers enforce their own hard limits. sherpa-onnx
    /// 1.13.8 silently returns empty text for Moonshine v2 segments longer than ~9.2 s
    /// (k2-fsa/sherpa-onnx#3471), so keep this under that until the library is updated.
    static let maxSegmentSeconds = 8.0
    /// 0.1 s: shorter than any word; guards the recognizers against degenerate segments.
    private static let minSegmentSamples = speechSampleRate / 10
    /// Must cover a maximal segment plus its trailing pause plus the longest pre-roll.
    private static let historySamples = 12 * speechSampleRate
    private static let log = Logger(subsystem: "AviFone", category: "Speech")

    var clusterer = SpeakerClusterer()
    /// Can be swapped between utterances. Nil while no model is loaded; then nothing is recognized.
    var recognizer: (any TextRecognizer)?
    private let vad: VoiceActivityDetector
    private let embedder: SpeakerEmbedder

    /// The VAD consumes fixed windows; the remainder is carried between calls.
    private var window: [Float] = []

    /// The last few seconds given to the VAD, so a segment can start a little before the
    /// detector's cut (`TextRecognizer.preRollSeconds`).
    private var history = [Float](repeating: 0, count: historySamples)
    private var fedToVAD = 0
    private var lastSegmentEnd = 0  // pre-roll never reaches into the previous utterance

    /// Total samples fed so far; utterance positions are on this same running count.
    private(set) var samplesAccepted = 0
    private(set) var isSpeechDetected = false

    init(bundledModels: URL, recognizer: any TextRecognizer) throws {
        vad = try VoiceActivityDetector(
            model: bundledModels.appending(path: "silero_vad.onnx"),
            threshold: 0.4,  // 0.5 missed quiet and distant speakers
            minSilence: 0.5,
            minSpeech: 0.15,  // keep short replies ("yes", "no")
            maxSpeech: Float(Self.maxSegmentSeconds))
        embedder = try SpeakerEmbedder(model: bundledModels.appending(path: "nemo_en_speakerverification_speakernet.onnx"))
        self.recognizer = recognizer
        window.reserveCapacity(VoiceActivityDetector.windowSize)
    }

    /// Feeds 16 kHz mono audio; returns any utterances that finished. A recognizer error costs
    /// only the utterance it happened on; the last one is thrown after all audio was consumed.
    func accept(_ samples: [Float]) throws -> [Utterance] {
        var done: [Utterance] = []
        var failure: (any Error)?
        samplesAccepted += samples.count
        var rest = samples[...]
        while !rest.isEmpty {
            let piece = rest.prefix(VoiceActivityDetector.windowSize - window.count)
            window += piece
            rest = rest.dropFirst(piece.count)
            if window.count == VoiceActivityDetector.windowSize {
                feedWindow()
                do { try drain(into: &done) } catch { failure = error }
            }
        }
        if let failure, done.isEmpty { throw failure }
        return done
    }

    private func feedWindow() {
        vad.accept(window)
        isSpeechDetected = vad.isSpeechDetected
        for (i, sample) in window.enumerated() { history[(fedToVAD + i) % history.count] = sample }
        fedToVAD += window.count
        window.removeAll(keepingCapacity: true)
    }

    /// Marks the start of a session: drops the partial window left over from the previous one and
    /// returns the running position that the new session's timestamps anchor to. The VAD itself
    /// is not reset, because that would restart its sample counter.
    func startSession() -> Int {
        samplesAccepted -= window.count
        window.removeAll(keepingCapacity: true)
        return samplesAccepted
    }

    /// Ends the session: finishes whatever utterance is in progress.
    func flush() throws -> [Utterance] {
        var done: [Utterance] = []
        if !window.isEmpty {  // the VAD only takes whole windows; pad the last one
            let missing = VoiceActivityDetector.windowSize - window.count
            window += repeatElement(0, count: missing)
            samplesAccepted += missing
            feedWindow()
        }
        vad.flush()
        isSpeechDetected = false
        try drain(into: &done)
        return done
    }

    private func drain(into done: inout [Utterance]) throws {
        while let segment = vad.next() {
            // The VAD occasionally emits a degenerate (empty or tiny) segment; recognizers can't
            // use it and Whisper crashes on empty input.
            if segment.samples.count < Self.minSegmentSamples { continue }
            let samples = preRoll(before: segment.start) + segment.samples
            lastSegmentEnd = segment.start + segment.samples.count
            if let utterance = try transcribe(samples, start: segment.start, length: segment.samples.count) {
                done.append(utterance)
            }
        }
    }

    /// The audio just before `start` that the recognizer wants to hear too.
    private func preRoll(before start: Int) -> [Float] {
        let wanted = Int((recognizer?.preRollSeconds ?? 0) * Double(speechSampleRate))
        let from = max(start - wanted, fedToVAD - history.count, lastSegmentEnd, 0)
        return from < start ? (from..<start).map { history[$0 % history.count] } : []
    }

    /// Text for one segment of any length. The VAD's maximum is a soft target (it only lowers the
    /// pause it needs to cut), so the recognizer's own limit is enforced here: an over-long
    /// segment is decoded in equal pieces and the text joined.
    func recognizeText(_ samples: [Float]) throws -> String {
        guard let recognizer, samples.count >= Self.minSegmentSamples else { return "" }
        let limit = Int(recognizer.maxSegmentSeconds * Double(speechSampleRate))
        let pieces = (samples.count + limit - 1) / limit
        let size = (samples.count + pieces - 1) / pieces
        return try stride(from: 0, to: samples.count, by: size)
            .map { try recognizer.transcribe(Array(samples[$0..<min($0 + size, samples.count)])) }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `samples` may carry pre-roll; `length` is the detected speech, which the timestamps cover.
    private func transcribe(_ samples: [Float], start: Int, length: Int) throws -> Utterance? {
        let text = try recognizeText(samples)
        let seconds = Double(length) / Double(speechSampleRate)
        guard text.contains(where: { $0.isLetter || $0.isNumber }) else {
            // A second or more of detected speech with no words is the signature of a decode
            // failure rather than a cough, so leave a trace in the log.
            if seconds >= 1 {
                Self.log.warning("\(self.recognizer?.modelID ?? "no model") returned nothing for a \(seconds, format: .fixed(precision: 1)) s segment")
            }
            return nil
        }
        let speaker = embedder.embedding(of: samples).map { clusterer.assign($0, durationSeconds: seconds) }
        return Utterance(
            speaker: speaker ?? SpeakerClusterer.labels[0], text: text, start: start, end: start + length)
    }
}
