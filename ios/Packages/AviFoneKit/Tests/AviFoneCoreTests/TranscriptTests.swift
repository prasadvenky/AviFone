import Foundation
import Testing
@testable import AviFoneCore

struct TranscriptTests {
    private func at(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: seconds) }

    @Test func keepsLinesInTimeOrder() {
        var t = Transcript()
        t.add(speaker: "S2", text: "later", start: at(5), end: at(6))
        t.add(speaker: "S1", text: "first", start: at(1), end: at(2.5))
        t.add(speaker: "S1", text: "same time, added after", start: at(5), end: at(6))
        #expect(t.lines.map(\.text) == ["first", "later", "same time, added after"])
    }

    @Test func pruneDropsLinesOlderThanTheWindow() {
        var t = Transcript(window: 15 * 60)
        t.add(speaker: "S1", text: "old", start: at(0), end: at(1))
        t.add(speaker: "S1", text: "recent", start: at(600), end: at(601))
        let early = t.prune(now: at(15 * 60))  // "old" ended 14:59 ago
        let late = t.prune(now: at(16 * 60))
        #expect(!early)
        #expect(late)
        #expect(t.lines.map(\.text) == ["recent"])
    }

    @Test func promptTextUsesCurrentNamesAndMerges() {
        var registry = SpeakerRegistry()
        registry.rename("S1", to: "Priya")
        _ = registry.merge("S3", into: "S1")
        var t = Transcript()
        t.add(speaker: "S1", text: "hello", start: at(0), end: at(1))
        t.add(speaker: "S2", text: "hi", start: at(2), end: at(3))
        t.add(speaker: "S3", text: "it's me again", start: at(4), end: at(5))
        let lines = t.promptText(speakers: registry).split(separator: "\n")
        #expect(lines[0].wholeMatch(of: /\[\d\d:\d\d\] Priya: hello/) != nil, "\(lines[0])")
        #expect(lines[1].hasSuffix("Speaker 2: hi"))
        #expect(lines[2].hasSuffix("Priya: it's me again"))
    }

    @Test func cleaningKeepsTheOriginalForTheSummary() {
        var t = Transcript()
        t.add(speaker: "S1", text: "um hello", start: at(0), end: at(1))
        t.setCleaned("Hello.", for: t.lines[0].id)
        t.setCleaned("gone", for: 99)
        #expect(t.lines.map(\.cleaned) == ["Hello."])
        #expect(t.promptText(speakers: SpeakerRegistry()).hasSuffix(": um hello"))
    }
}

struct TranscriptCleanupTests {
    private func english(_ original: String, _ reply: String) -> String? {
        TranscriptCleanup.accept(original: original, reply: reply, english: true)
    }
    private func other(_ original: String, _ reply: String) -> String? {
        TranscriptCleanup.accept(original: original, reply: reply, english: false)
    }

    @Test func acceptsPunctuationCapitalsAndDroppedHesitations() {
        #expect(english("so um i, uh, i think we don’t go", "So I think we don't go.") == "So I think we don't go.")
        #expect(english("the the train leaves at 10:30", "\"The train leaves at 10:30.\"") == "The train leaves at 10:30.")
        #expect(english("hello there", "<think>\n</think>\nHello\nthere.") == "Hello there.")
    }

    @Test(arguments: [
        ("we can not go", "We can go."),
        ("send it to ben", "Send it to Dan."),
        ("what time is it", "What time is it? It is noon."),
        ("is it late", "It is late."),
        ("we should go now", "We should"),
        ("hello there", "Here is the cleaned line: Hello there."),
    ])
    func rejectsChangedAddedMissingOrReorderedWords(original: String, reply: String) {
        #expect(english(original, reply) == nil)
    }

    @Test(arguments: [
        ("call five five one", "Call five one."),
        ("it was very very good", "It was very good."),
        ("it costs $5", "It costs 5."),
        ("it is -5 outside", "It is 5 outside."),
        ("about 3.5 percent", "About 35 percent."),
        ("uh huh", "Huh."),
    ])
    func keepsRepeatsAndSymbolsThatCarryMeaning(original: String, reply: String) {
        #expect(english(original, reply) == nil)
    }

    @Test func rejectsEmptyRepliesAndMarkup() {
        #expect(english("um", "") == nil)
        #expect(english("um", ".") == nil)
        #expect(english("hello there", "**Hello there.**") == nil)
    }

    @Test func englishFillersAreRealWordsElsewhere() {
        #expect(other("wir treffen uns um acht", "Wir treffen uns acht.") == nil)
        #expect(other("uh मैं कल आऊँगा", "मैं कल आऊँगा।") == "मैं कल आऊँगा।")
        #expect(other("मैं कल नहीं आऊँगा", "मैं कल आऊँगा।") == nil)
    }
}
