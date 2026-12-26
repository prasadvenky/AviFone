import AviFoneCore
import Foundation
import FoundationModels

/// Summaries and transcript cleanup from the model behind Apple Intelligence. iOS owns the
/// model, so there is nothing to download or store. Transcripts and answers are never logged.
public struct AppleIntelligenceTextModel: LocalTextModel {
    public let label = "Apple Intelligence · on device"

    public init() {}

    /// The device supports Apple Intelligence, it is turned on, and its model is ready.
    public static var isAvailable: Bool { SystemLanguageModel.default.isAvailable }

    /// The input is a real conversation, so use the guardrails meant for transforming text.
    private var model: SystemLanguageModel { SystemLanguageModel(guardrails: .permissiveContentTransformations) }

    @Generable
    struct Summary {
        @Guide(description: "One short line saying what the conversation is about")
        var topic: String
        @Guide(description: "Concise key points, naming who said what where it matters", .maximumCount(6))
        var points: [String]
        @Guide(description: "Decisions, open questions or to-dos; empty if there are none", .maximumCount(6))
        var actionItems: [String]
    }

    public func summarize(_ transcript: String, now: Date) async throws -> ConversationSummary {
        do {
            return try await summary(of: SummaryPrompt.truncate(transcript), now: now)
        } catch where !(error is CancellationError) && transcript.utf16.count > SummaryPrompt.retryLength {
            // Most likely too many tokens; see `withShorterRetry`.
            return try await summary(of: SummaryPrompt.truncate(transcript, maxLength: SummaryPrompt.retryLength), now: now)
        }
    }

    private func summary(of transcript: String, now: Date) async throws -> ConversationSummary {
        let session = LanguageModelSession(model: model, instructions: SummaryPrompt.instructions)
        let reply = try await session.respond(
            to: transcript, generating: Summary.self,
            options: GenerationOptions(temperature: 0.3, maximumResponseTokens: 512)).content
        return ConversationSummary(topic: reply.topic, points: reply.points, actionItems: reply.actionItems, updatedAt: now)
    }

    public func clean(_ line: String) async throws -> String {
        let session = LanguageModelSession(model: model, instructions: TranscriptCleanup.instructions)
        return try await session.respond(
            to: "Line: \(line)\nCleaned:",
            options: GenerationOptions(temperature: 0, maximumResponseTokens: 256)).content
    }
}
