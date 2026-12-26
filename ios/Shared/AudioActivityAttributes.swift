import ActivityKit
import AppIntents

/// What the Lock Screen shows while the microphone is on.
struct AudioActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var listening: Bool
        var transcribing: Bool
        /// iOS gave the microphone to something else, such as a phone call.
        var paused = false
        /// Name of the headphones.
        var output: String?

        var title: String {
            if paused { return "Paused" }
            return switch (listening, transcribing) {
            case (true, true): "Listening and transcribing"
            case (false, true): "Transcribing"
            default: "Listening"
            }
        }

        var detail: String {
            if listening, let output { return "Microphone → \(output)" }
            return transcribing ? "On this iPhone only" : "Microphone"
        }

        var symbol: String { listening ? "headphones" : "text.bubble" }
    }
}

/// The Stop button. iOS runs it inside the app's process, where the app installs `stop`.
struct StopAudioIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Stop AviFone"
    static let isDiscoverable = false
    @MainActor static var stop: () -> Void = {}

    @MainActor
    func perform() async throws -> some IntentResult {
        Self.stop()
        return .result()
    }
}
