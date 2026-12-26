@testable import SpeechEngine
import Testing

struct FallbackRecognizerTests {
    private final class Fake: TextRecognizer {
        struct Blocked: Error {}
        let modelID: String
        let preRollSeconds = 0.5
        let maxSegmentSeconds = 28.0
        var fails = false
        var calls = 0

        init(_ id: String) { modelID = id }

        func transcribe(_ samples: [Float]) throws -> String {
            calls += 1
            if fails { throw Blocked() }
            return modelID
        }
    }

    @Test func fallsBackWithoutLosingTheUtteranceThenRecovers() throws {
        let primary = Fake("apple")
        let standIn = Fake("standin")
        let start = ContinuousClock.now
        var now = start
        var loads = 0
        var changes: [Bool] = []
        let recognizer = FallbackRecognizer(
            primary, retryAfter: .seconds(30), now: { now }, onFallback: { changes.append($0 != nil) },
            makeFallback: { loads += 1; return standIn })

        #expect(try recognizer.transcribe([0]) == "apple")
        #expect(loads == 0, "the fallback is only loaded when needed")

        primary.fails = true
        #expect(try recognizer.transcribe([0]) == "standin")
        #expect(try recognizer.transcribe([0]) == "standin")
        #expect(primary.calls == 2, "not retried straight away")
        now = start + .seconds(30)
        #expect(try recognizer.transcribe([0]) == "standin")
        #expect(primary.calls == 3)

        primary.fails = false
        now = start + .seconds(60)
        #expect(try recognizer.transcribe([0]) == "apple")
        #expect(changes == [true, false])
        #expect(loads == 1)
    }

    @Test func segmentsAreShortEnoughForEveryFallback() {
        let recognizer = FallbackRecognizer(Fake("apple"), makeFallback: { Fake("standin") })
        #expect(recognizer.maxSegmentSeconds == LocalTranscriber.maxSegmentSeconds)
        #expect(recognizer.preRollSeconds == 0)
    }
}
