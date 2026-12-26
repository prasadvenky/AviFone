import Foundation
@testable import SpeechEngine
import Testing

/// A known 4-speaker recording with synthetic voices, and what is said in it.
struct Conversation {
    struct Turn: Equatable {
        let start, end: Double
        let voice, text: String
    }

    let audio: [Float]
    let turns: [Turn]

    init() throws {
        let fixtures = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
        let wav = try Data(contentsOf: fixtures.appending(path: "conversation4_16k.wav"))
        func int32(_ offset: Int) -> Int { Int(wav[offset..<offset + 4].enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << (8 * $1.offset) }) }
        try #require(int32(24) == speechSampleRate)
        // Find the "data" chunk (ffmpeg may add a LIST chunk before it).
        var position = 12
        while wav[position..<position + 4] != Data("data".utf8) { position += 8 + int32(position + 4) }
        let samples = wav[position + 8..<position + 8 + int32(position + 4)]
        audio = samples.withUnsafeBytes { $0.loadUnaligned(as: [Int16].self, count: samples.count / 2) }.map { Float($0) / 32768 }

        turns = try String(contentsOf: fixtures.appending(path: "conversation4_truth.tsv"), encoding: .utf8)
            .split(separator: "\n").filter { !$0.hasPrefix("#") }
            .map { line in
                let fields = line.split(separator: "\t").map(String.init)
                return Turn(start: Double(fields[0])!, end: Double(fields[1])!, voice: fields[2], text: fields[3])
            }
    }

    /// Two consecutive turns with the pause between them removed: ~12 s of continuous speech.
    var longSpeech: (audio: [Float], words: [String]) {
        let pair = turns.prefix(2)
        return (pair.flatMap { audio[Int($0.start * 16000)..<Int($0.end * 16000)] }, pair.flatMap { Self.words($0.text) })
    }

    /// The turn that an utterance overlaps most.
    func turn(of utterance: Utterance) -> Turn {
        let (start, end) = (Double(utterance.start) / 16000, Double(utterance.end) / 16000)
        func overlap(_ turn: Turn) -> Double { min(end, turn.end) - max(start, turn.start) }
        return turns.max { overlap($0) < overlap($1) }!
    }

    static func words(_ text: String) -> [String] {
        text.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) && $0 != "'" }.map(String.init)
    }

    /// The share of `reference` that was heard.
    static func recall(_ text: String, of reference: [String]) -> Double {
        let heard = Set(words(text))
        return Double(reference.count(where: heard.contains)) / Double(reference.count)
    }
}

private extension UnsafeRawBufferPointer {
    func loadUnaligned(as: [Int16].Type, count: Int) -> [Int16] {
        (0..<count).map { Int16(littleEndian: loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self)) }
    }
}

/// The models that scripts/fetch-speech-models.sh put in ios/.speech-models. The simulator can
/// read the Mac's files, so the tests don't need them inside a bundle.
let bundledModels = URL(filePath: #filePath)  // ios/Packages/AviFoneKit/Tests/SpeechEngineTests/X.swift
    .appending(path: "../../../../../.speech-models/models").standardizedFileURL
let hasBundledModels = FileManager.default.fileExists(atPath: bundledModels.path(percentEncoded: false))
