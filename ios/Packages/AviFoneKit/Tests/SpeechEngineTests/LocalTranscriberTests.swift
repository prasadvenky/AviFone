import AviFoneCore
import Foundation
@testable import SpeechEngine
import Testing

/// Runs the real bundled models on a recording, without a microphone.
@Suite(.enabled(if: hasBundledModels, "Run scripts/fetch-speech-models.sh first"))
struct LocalTranscriberTests {
    private func makeTranscriber() throws -> LocalTranscriber {
        try LocalTranscriber(bundledModels: bundledModels, recognizer: makeMoonshine())
    }

    private func makeMoonshine() throws -> any TextRecognizer {
        try makeRecognizer(
            SpeechModelCatalog.moonshineTiny,
            files: SpeechModelFiles(bundled: bundledModels, downloaded: .temporaryDirectory), language: .english)
    }

    /// Feeds 100 ms blocks, like the live pump.
    private func run(_ transcriber: LocalTranscriber, on audio: [Float]) throws -> [Utterance] {
        var utterances: [Utterance] = []
        for start in stride(from: 0, to: audio.count, by: 1600) {
            utterances += try transcriber.accept(Array(audio[start..<min(start + 1600, audio.count)]))
        }
        return utterances + (try transcriber.flush())
    }

    @Test func transcribesAndSeparatesFourSpeakers() throws {
        let conversation = try Conversation()
        let transcriber = try makeTranscriber()
        let utterances = try run(transcriber, on: conversation.audio)
        #expect(transcriber.clusterer.speakerCount == 4)

        // Speaker consistency: each true voice should map to one label.
        let labelsByVoice = Dictionary(grouping: utterances) { conversation.turn(of: $0).voice }.mapValues { group in
            Dictionary(grouping: group, by: \.speaker).mapValues(\.count).max { $0.value < $1.value }!
        }
        let purity = Double(labelsByVoice.values.reduce(0) { $0 + $1.value }) / Double(utterances.count)
        #expect(purity >= 0.9)
        #expect(Set(labelsByVoice.values.map(\.key)).count == 4, "each voice has its own label")

        // Text: most reference words of most turns should be recognized.
        let recognized = conversation.turns.count { turn in
            let text = utterances.filter { conversation.turn(of: $0) == turn }.map(\.text).joined(separator: " ")
            return Conversation.recall(text, of: Conversation.words(turn.text)) >= 0.6
        }
        #expect(recognized >= 14, "of \(conversation.turns.count) turns")
    }

    /// sherpa-onnx 1.13.8 decodes Moonshine v2 segments over ~9.2 s to empty text, so the VAD
    /// must split before that.
    @Test func longUtteranceIsNotLost() throws {
        let speech = try Conversation().longSpeech
        try #require(speech.audio.count > 9 * 16000 + 3200)
        let text = try run(makeTranscriber(), on: speech.audio).map(\.text).joined(separator: " ")
        #expect(Conversation.recall(text, of: speech.words) >= 0.6)
    }

    /// The same stretch handed to the recognizer as one segment must be split, not lost.
    @Test func recognizesSegmentsOverTheLimitInPieces() throws {
        let speech = try Conversation().longSpeech
        let text = try makeTranscriber().recognizeText(speech.audio)
        #expect(Conversation.recall(text, of: speech.words) >= 0.6)
    }

    /// Positions keep counting across sessions, and a swapped-in recognizer is used at once.
    @Test func keepsWorkingAcrossSessionsAndSwaps() throws {
        let conversation = try Conversation()
        let turn = conversation.turns[0]
        let audio = Array(conversation.audio[..<Int(turn.end * 16000 + 8000)])
        let transcriber = try makeTranscriber()
        let first = try run(transcriber, on: audio)
        #expect(!first.isEmpty)

        let base = transcriber.startSession()
        #expect(base >= audio.count)
        transcriber.recognizer = try makeMoonshine()
        let second = try run(transcriber, on: audio)
        #expect(!second.isEmpty)
        #expect(second.allSatisfy { $0.start >= base })
    }

    @Test func aModelThatCannotLoadIsReplacedByTheBundledOne() async throws {
        let service = SpeechService(files: SpeechModelFiles(bundled: bundledModels, downloaded: .temporaryDirectory))
        let wanted = try #require(SpeechModelCatalog.all.first { !$0.isBundled && !$0.isSystem })
        let loaded = try await service.prepare(.init(model: wanted, language: .english))
        #expect(loaded.model == SpeechModelCatalog.moonshineTiny)
        #expect(loaded.problem?.contains(wanted.displayName) == true)

        let speech = try Conversation().longSpeech
        var utterances = try await service.accept(speech.audio)
        utterances += try await service.flush()
        #expect(!utterances.isEmpty)
        #expect(!service.isSpeechDetected)
    }
}
