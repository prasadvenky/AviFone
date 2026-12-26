import AviFoneCore
import Foundation
@testable import LocalAI
import Testing

/// Runs the real downloaded model. Put the file that `LLMCatalog` pins into ios/.speech-models/llm
/// to enable this; it is skipped otherwise.
private let modelFile = URL(filePath: #filePath)
    .appending(path: "../../../../../.speech-models/llm").standardizedFileURL
    .appending(path: LLMCatalog.default.file.name)

@Suite(.serialized, .enabled(if: modelFile.fileSize == LLMCatalog.default.file.sizeBytes, "Model file not present"))
struct LiteRTTextModelTests {
    private static let model = LiteRTTextModel(
        name: "Qwen3", modelFile: modelFile, cacheDirectory: .cachesDirectory.appending(path: "litertlm-test"))

    @Test func summarizesAConversation() async throws {
        let transcript = """
            [10:02] Ana: So are we still doing the Portland trip next weekend?
            [10:02] Ben: I think so. I checked the train, there's one at eight on Friday morning.
            [10:03] Ana: Eight is fine. Did you book the hotel yet?
            [10:03] Ben: Not yet, I wanted to confirm with Chloe first, she wasn't sure she could come.
            [10:04] Chloe: I can come, but I have to be back by Sunday evening for work.
            [10:04] Ana: Okay, so two nights. Ben, can you book the hotel tonight?
            [10:05] Ben: Yes, I'll do it tonight and send you both the confirmation.
            [10:05] Chloe: And I'll buy the train tickets, send me your full names.
            """
        let summary = try await Self.model.summarize(transcript, now: .now)
        #expect(!summary.points.isEmpty)
        let text = ([summary.topic] + summary.points + summary.actionItems).joined(separator: " ").lowercased()
        #expect(["trip", "portland", "train", "friday"].contains(where: text.contains), "\(text)")
    }

    /// The model may rewrite too much; what matters is that most replies keep the wording.
    @Test func cleansLines() async throws {
        let lines = [
            "um so are we still doing the portland trip next weekend",
            "i think so i checked the train there's one at eight on friday morning",
            "uh eight is fine did you book the hotel yet",
            "not yet i i wanted to confirm with chloe first",
            "i can come but i have to be back by sunday evening for work",
            "what time does the the train get in",
        ]
        var accepted = 0
        for line in lines {
            let reply = try await Self.model.clean(line)
            if TranscriptCleanup.accept(original: line, reply: reply, english: true) != nil { accepted += 1 }
        }
        #expect(accepted * 2 >= lines.count)
    }
}
