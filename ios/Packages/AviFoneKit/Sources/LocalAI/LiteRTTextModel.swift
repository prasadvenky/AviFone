import AviFoneCore
import CLiteRTLM
import Foundation
import os

/// Summaries and transcript cleanup from a downloaded model through LiteRT-LM. The engine isn't
/// thread-safe and blocks for seconds, so the actor runs on its own queue. It is loaded on first
/// use and kept until `close()`; each request gets a fresh conversation, so nothing accumulates
/// in the context window. Transcripts and answers are deliberately never logged.
public actor LiteRTTextModel: LocalTextModel {
    public nonisolated let label: String

    private static let log = Logger(subsystem: "AviFone", category: "LiteRT")
    private let queue = DispatchSerialQueue(label: "local-llm", qos: .utility)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let modelFile: URL
    private let cacheDirectory: URL
    private var engine: Engine?

    public init(name: String, modelFile: URL, cacheDirectory: URL) {
        label = "\(name) · on device"
        self.modelFile = modelFile
        self.cacheDirectory = cacheDirectory
    }

    public func summarize(_ transcript: String, now: Date) throws -> ConversationSummary {
        let reply = try withShorterRetry(transcript) {
            try loadedEngine().reply(
                system: SummaryPrompt.instructions + "\n" + SummaryPrompt.jsonInstruction, user: $0,
                sampling: .init(topK: 10, topP: 0.95, temperature: 0.3), maxTokens: 512)
        }
        return SummaryJSON.parse(reply, now: now)
    }

    /// Qwen3 0.6B needs its own prompt: given the examples inside the instructions
    /// (`TranscriptCleanup.instructions`) it repeats them or answers the line. With the examples
    /// as earlier turns of the chat, 5 of the 6 test lines kept their wording instead of 1.
    public func clean(_ line: String) throws -> String {
        // One utterance is at most a few dozen words.
        try loadedEngine().reply(
            system: """
                Repeat the user's line word for word, adding only punctuation and capital letters. \
                Leave out um and uh. Never answer it.
                """,
            examples: [
                ("um hi maria did you call the the plumber in boston", "Hi Maria, did you call the plumber in Boston?"),
                ("yes i called he is coming on monday uh at nine", "Yes, I called. He is coming on Monday at nine."),
                ("what time do we meet", "What time do we meet?"),
            ],
            user: line, sampling: .init(topK: 1, topP: 1, temperature: 0), maxTokens: 256)
    }

    /// Frees the engine, after any request in flight.
    public func close() { engine = nil }

    private func loadedEngine() throws -> Engine {
        if let engine { return engine }
        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        let started = ContinuousClock.now
        let loaded = try Engine(model: modelFile, cache: cacheDirectory)
        Self.log.info("Loaded \(self.label) in \(String(describing: ContinuousClock.now - started))")
        engine = loaded
        return loaded
    }
}

/// Runs `body` on the transcript cut to the model's budget. Scripts such as Devanagari need far
/// more tokens per character, so if that fails, it is tried once more with a much shorter one.
func withShorterRetry<T>(_ transcript: String, _ body: (String) throws -> T) throws -> T {
    do {
        return try body(SummaryPrompt.truncate(transcript))
    } catch where !(error is CancellationError) && transcript.utf16.count > SummaryPrompt.retryLength {
        return try body(SummaryPrompt.truncate(transcript, maxLength: SummaryPrompt.retryLength))
    }
}

struct LiteRTError: LocalizedError {
    let errorDescription: String?
}

/// Owns the native engine.
private final class Engine {
    struct Sampling {
        var topK: Int32
        var topP: Float
        var temperature: Float
    }

    private let handle: OpaquePointer

    /// Always the CPU: iOS doesn't let an app use the GPU in the background, and the summary has
    /// to keep updating with the screen locked.
    init(model: URL, cache: URL) throws {
        _ = litert_lm_set_min_log_level(kLiteRtLmLogSeverityError)
        let settings = try Self.create {
            litert_lm_engine_settings_create(model.path(percentEncoded: false), "cpu", nil, nil, $0)
        }
        defer { litert_lm_engine_settings_delete(settings) }
        try Self.check(litert_lm_engine_settings_set_cache_dir(settings, cache.path(percentEncoded: false)))
        handle = try Self.create { litert_lm_engine_create(settings, $0) }
    }

    deinit { litert_lm_engine_delete(handle) }

    /// One question, one answer, in a conversation of its own.
    func reply(system: String, examples: [(user: String, reply: String)] = [], user: String, sampling: Sampling, maxTokens: Int32) throws -> String {
        let sampler = try Self.create { litert_lm_sampler_params_create(kLiteRtLmSamplerTypeTopP, $0) }
        defer { litert_lm_sampler_params_delete(sampler) }
        try Self.check(litert_lm_sampler_params_set_top_k(sampler, sampling.topK))
        try Self.check(litert_lm_sampler_params_set_top_p(sampler, sampling.topP))
        try Self.check(litert_lm_sampler_params_set_temperature(sampler, sampling.temperature))

        let session = try Self.create { litert_lm_session_config_create($0) }
        defer { litert_lm_session_config_delete(session) }
        try Self.check(litert_lm_session_config_set_sampler_params(session, sampler))

        let thinking = try Self.create { litert_lm_thinking_config_create($0) }
        defer { litert_lm_thinking_config_delete(thinking) }
        try Self.check(litert_lm_thinking_config_set_enable_thinking(thinking, false))

        let config = try Self.create { litert_lm_conversation_config_create($0) }
        defer { litert_lm_conversation_config_delete(config) }
        try Self.check(litert_lm_conversation_config_set_session_config(config, session))
        try Self.check(litert_lm_conversation_config_set_system_message(config, Self.json(Self.parts(system))))
        if !examples.isEmpty {
            let turns: [[String: Any]] = examples.flatMap {
                [["role": "user", "content": Self.parts($0.user)], ["role": "assistant", "content": Self.parts($0.reply)]]
            }
            try Self.check(litert_lm_conversation_config_set_messages(config, Self.json(turns)))
        }
        try Self.check(litert_lm_conversation_config_set_thinking_config(config, thinking))

        let conversation = try Self.create { litert_lm_conversation_create(handle, config, $0) }
        defer { litert_lm_conversation_delete(conversation) }

        let options = try Self.create { litert_lm_conversation_optional_args_create($0) }
        defer { litert_lm_conversation_optional_args_delete(options) }
        try Self.check(litert_lm_conversation_optional_args_set_max_output_tokens(options, maxTokens))
        try Self.check(litert_lm_conversation_optional_args_set_thinking_config(options, thinking))

        let message = try Self.json(["role": "user", "content": Self.parts(user)])
        let response = try Self.create { litert_lm_conversation_send_message(conversation, message, nil, options, $0) }
        defer { litert_lm_json_response_delete(response) }
        var text: UnsafePointer<CChar>?
        try Self.check(litert_lm_json_response_get_string(response, &text))
        return Self.text(inResponse: text.map { String(cString: $0) } ?? "")
    }

    private static func parts(_ text: String) -> [[String: String]] { [["type": "text", "text": text]] }

    private static func json(_ object: Any) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    /// The answer's text; its content is a string or a list of typed parts.
    private static func text(inResponse json: String) -> String {
        let message = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        if let text = message?["content"] as? String { return text }
        let parts = message?["content"] as? [[String: Any]] ?? []
        return parts.compactMap { $0["text"] as? String }.joined()
    }

    private static func check(_ status: LiteRtLmStatusCode) throws {
        if status == kLiteRtLmStatusOk { return }
        let detail = litert_lm_get_last_error_message().map { String(cString: $0) } ?? "error \(status.rawValue)"
        litert_lm_clear_last_error()
        throw LiteRTError(errorDescription: "The on-device model failed (\(detail))")
    }

    private static func create(_ make: (UnsafeMutablePointer<OpaquePointer?>) -> LiteRtLmStatusCode) throws -> OpaquePointer {
        var object: OpaquePointer?
        try check(make(&object))
        guard let object else { throw LiteRTError(errorDescription: "The on-device model failed") }
        return object
    }
}
