import Foundation
import Testing
@testable import AviFoneCore

struct SummaryJSONTests {
    private let now = Date(timeIntervalSince1970: 42)
    private func parse(_ raw: String) -> ConversationSummary { SummaryJSON.parse(raw, now: now) }

    @Test func parsesCleanJSON() {
        let s = parse(#"{"topic":"Lunch plans","points":["Ana wants sushi","Ben prefers tacos"],"actionItems":["Book a table"]}"#)
        #expect(s == ConversationSummary(
            topic: "Lunch plans", points: ["Ana wants sushi", "Ben prefers tacos"], actionItems: ["Book a table"], updatedAt: now))
    }

    @Test func jsonNullsAreNotShownAsText() {
        let s = parse(#"{"topic": null, "points": ["Cut travel", null], "actionItems": null}"#)
        #expect(s == ConversationSummary(topic: "", points: ["Cut travel"], actionItems: [], updatedAt: now))
    }

    @Test func stripsFencesAndSurroundingProse() {
        let s = parse("Here is the summary:\n```json\n{\"topic\": \"Budget\", \"points\": [\"Cut travel\"], \"actionItems\": []}\n```\nHope this helps!")
        #expect(s.topic == "Budget")
        #expect(s.points == ["Cut travel"])
    }

    @Test func ignoresThinkBlocks() {
        let s = parse("<think>\nThe users talk about {braces} in a plan.\n</think>\n{\"topic\":\"Plan\",\"points\":[\"One\"],\"actionItems\":[]}")
        #expect(s.topic == "Plan")
        #expect(s.points == ["One"])
    }

    @Test func acceptsKeyAliasesAndObjectItems() {
        let s = parse(#"{"topic":"X","key_points":[{"text":"A"},{"point":"B"}],"action_items":["Do C"]}"#)
        #expect(s.points == ["A", "B"])
        #expect(s.actionItems == ["Do C"])
    }

    @Test func fallsBackToBulletLines() {
        let s = parse("- First thing\n• Second thing\n3. Third thing\n\n")
        #expect(s.topic == "")
        #expect(s.points == ["First thing", "Second thing", "Third thing"])
    }

    @Test func emptyAnswerGivesEmptySummary() {
        #expect(parse("") == ConversationSummary(topic: "", points: [], actionItems: [], updatedAt: now))
    }

    @Test func malformedJSONFallsBackInsteadOfFailing() {
        #expect(!parse(#"{"topic": "Broken", "points": ["unterminated"#).points.isEmpty)
    }
}

struct SummaryPromptTests {
    private let lines = (1...50).map { "[10:\($0 < 10 ? "0" : "")\($0)] Speaker \($0 % 3 + 1): line number \($0) with some words" }
    private var transcript: String { lines.joined(separator: "\n") }

    @Test func shortTranscriptIsUntouched() {
        #expect(SummaryPrompt.truncate(transcript, maxLength: transcript.count) == transcript)
        #expect(SummaryPrompt.truncate("a\nb", maxLength: 10) == "a\nb")
    }

    @Test func keepsTheNewestWholeLinesWithinBudget() {
        let out = SummaryPrompt.truncate(transcript, maxLength: 400)
        #expect(out.utf16.count <= 400)
        let parts = out.split(separator: "\n").map(String.init)
        #expect(parts.first == SummaryPrompt.omittedMarker)
        let kept = Array(parts.dropFirst())
        #expect(!kept.isEmpty)
        #expect(kept == lines.suffix(kept.count))
    }

    @Test func singleOversizedLineIsCutToItsTail() {
        let out = SummaryPrompt.truncate(String(repeating: "x", count: 1000) + "END", maxLength: 100)
        #expect(out.utf16.count <= 100)
        #expect(out.hasPrefix(SummaryPrompt.omittedMarker) && out.hasSuffix("xEND"))
    }

    @Test func budgetCountsCodeUnitsNotCharacters() {
        let hindi = String(repeating: "नमस्ते ", count: 2000)
        #expect(SummaryPrompt.truncate(hindi).utf16.count <= SummaryPrompt.maxLength)
    }
}
