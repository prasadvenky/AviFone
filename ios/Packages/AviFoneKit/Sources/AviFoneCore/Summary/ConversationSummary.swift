import Foundation

public struct ConversationSummary: Equatable, Sendable {
    public var topic: String
    public var points: [String]
    public var actionItems: [String]
    public var updatedAt: Date

    public init(topic: String, points: [String], actionItems: [String], updatedAt: Date) {
        self.topic = topic
        self.points = points
        self.actionItems = actionItems
        self.updatedAt = updatedAt
    }
}

/// A language model on this device: writes summaries and tidies transcript lines.
public protocol LocalTextModel: Sendable {
    /// Short name shown next to the summary, e.g. "Apple Intelligence · on device".
    var label: String { get }

    /// Turns the last 15 minutes of transcript text into a summary.
    func summarize(_ transcript: String, now: Date) async throws -> ConversationSummary

    /// Rewrites one transcript line; the reply is unchecked (see `TranscriptCleanup.accept`).
    func clean(_ line: String) async throws -> String
}
