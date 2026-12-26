import Testing
@testable import AviFoneCore

struct SpeakerRegistryTests {
    @Test func defaultNamesAndColorsFollowTheLabel() {
        let r = SpeakerRegistry()
        #expect(r.speaker("S3") == Speaker(label: "S3", name: "Speaker 3", colorIndex: 2))
    }

    @Test func renameAndBlankRenameRestoresDefault() {
        var r = SpeakerRegistry()
        r.rename("S2", to: "  Marco ")
        #expect(r.speaker("S2").name == "Marco")
        r.rename("S2", to: " ")
        #expect(r.speaker("S2").name == "Speaker 2")
    }

    @Test func mergeRedirectsLabelAndReportsWhatToMerge() throws {
        var r = SpeakerRegistry()
        r.rename("S1", to: "Priya")
        let merged = r.merge("S3", into: "S1")
        #expect(try #require(merged) == ("S3", "S1"))
        #expect(r.speaker("S3") == Speaker(label: "S1", name: "Priya", colorIndex: 0))
        // Already the same person: nothing to do.
        let again = r.merge("S3", into: "S1")
        #expect(again == nil)
        // Chains resolve to the final target.
        _ = r.merge("S1", into: "S2")
        #expect(r.resolve("S3") == "S2")
    }
}

struct SpeakerClustererTests {
    private struct Voices {
        private var state: UInt64 = 7
        private mutating func random() -> Float {  // SplitMix64, so runs are repeatable
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Float((z ^ (z >> 31)) >> 40) / Float(1 << 24) * 2 - 1
        }
        mutating func voice() -> [Float] { (0..<64).map { _ in random() } }
        /// A noisy sample of `base`: high similarity to it, low to other random voices.
        mutating func utterance(_ base: [Float], noise: Float = 0.25) -> [Float] { base.map { $0 + random() * noise } }
    }

    @Test func groupsUtterancesByVoice() {
        var v = Voices()
        let (a, b, c) = (v.voice(), v.voice(), v.voice())
        var clusterer = SpeakerClusterer()
        let labels = [a, b, a, c, b, a, c].map { clusterer.assign(v.utterance($0), durationSeconds: 3) }
        #expect(labels == ["S1", "S2", "S1", "S3", "S2", "S1", "S3"])
        #expect(clusterer.speakerCount == 3)
    }

    @Test func capsAtFourSpeakersAndUsesTheNearest() {
        var v = Voices()
        let voices = (0..<5).map { _ in v.voice() }
        var c = SpeakerClusterer()
        for voice in voices.prefix(4) { _ = c.assign(v.utterance(voice), durationSeconds: 3) }
        #expect(c.speakerCount == 4)
        // A fifth voice can't open a new slot, and known voices still map back to themselves.
        _ = c.assign(v.utterance(voices[4]), durationSeconds: 3)
        #expect(c.speakerCount == 4)
        let label1 = c.assign(v.utterance(voices[1]), durationSeconds: 3)
        #expect(label1 == "S2")
    }

    @Test func aFifthVoiceDoesNotMoveTheVoiceModelItIsGivenTo() {
        var v = Voices()
        let voices = (0..<5).map { _ in v.voice() }
        var c = SpeakerClusterer()
        for voice in voices.prefix(4) { _ = c.assign(v.utterance(voice), durationSeconds: 3) }
        // Without the guard, 50 long utterances would turn the nearest speaker into the fifth voice.
        for _ in 0..<50 { _ = c.assign(v.utterance(voices[4]), durationSeconds: 3) }
        for (i, voice) in voices.prefix(4).enumerated() {
            let label2 = c.assign(v.utterance(voice), durationSeconds: 3)
            #expect(label2 == "S\(i + 1)")
        }
    }

    @Test func shortUtterancesDoNotMoveTheVoiceModel() {
        var v = Voices()
        let (a, b) = (v.voice(), v.voice())
        var c = SpeakerClusterer()
        _ = c.assign(v.utterance(a), durationSeconds: 3)
        // Many short, very noisy blips must not drag the mean of S1 toward noise.
        for _ in 0..<50 { _ = c.assign(v.utterance(a, noise: 0.9), durationSeconds: 0.4) }
        let label3 = c.assign(v.utterance(a), durationSeconds: 3)
        #expect(label3 == "S1")
        let label4 = c.assign(v.utterance(b), durationSeconds: 3)
        #expect(label4 == "S2")
    }

    @Test func mergeFoldsVoicesAndNeverReusesTheLabel() {
        var v = Voices()
        let (a, b, d) = (v.voice(), v.voice(), v.voice())
        var c = SpeakerClusterer()
        let label5 = c.assign(v.utterance(a), durationSeconds: 3)
        #expect(label5 == "S1")
        let label6 = c.assign(v.utterance(b), durationSeconds: 3)
        #expect(label6 == "S2")
        c.merge("S2", into: "S1")
        #expect(c.speakerCount == 1)
        // The merged model still knows b, and a new voice gets S3, not S2.
        let label7 = c.assign(v.utterance(b), durationSeconds: 3)
        #expect(label7 == "S1")
        let label8 = c.assign(v.utterance(d), durationSeconds: 3)
        #expect(label8 == "S3")
    }
}
