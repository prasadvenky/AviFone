@testable import AviFone
import AviFoneCore
import Foundation
import LocalAI
import SpeechEngine
import Testing

/// Drives the whole pipeline inside the app, with a recording in place of the microphone.
@MainActor
struct TranscriptionControllerTests {
    private let defaults: UserDefaults
    private let microphone: RecordedMicrophone
    private let controller: TranscriptionController

    init() throws {
        let name = "test-\(UUID())"
        defaults = UserDefaults(suiteName: name)!
        let recording = try #require(Bundle(for: Token.self).url(forResource: "conversation4_16k", withExtension: "wav"))
        microphone = try RecordedMicrophone(recording, speed: 20)
        let empty = URL.temporaryDirectory.appending(path: name)
        controller = TranscriptionController(
            microphone: microphone,
            speechModels: SpeechModelManager(root: empty),
            localModels: LocalModelManager(directory: empty, appleIntelligenceAvailable: { false }),
            files: SpeechModelFiles(bundled: Bundle.main.resourceURL!.appending(path: "models"), downloaded: empty),
            defaults: defaults)
    }

    private final class Token {}

    private func wait(for seconds: Double = 30, until done: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !done(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        try #require(done())
    }

    @Test func needsConsentFirst() async {
        await controller.start()
        #expect(!controller.isTranscribing)
        controller.giveConsent()
        #expect(defaults.bool(forKey: "transcribe_consent_local"))
    }

    @Test func transcribesNamesAndMergesSpeakers() async throws {
        controller.giveConsent()
        await controller.start()
        #expect(controller.isTranscribing)
        try await wait { Set(controller.speakers.values).count >= 2 }
        #expect(controller.activeSpeechModel == SpeechModelCatalog.moonshineTiny, "the default isn't downloaded")

        controller.renameSpeaker("S1", to: "Priya")
        #expect(controller.speakers["S1"]?.name == "Priya")
        controller.mergeSpeaker("S2", into: "S1")
        #expect(controller.speakers["S2"]?.name == "Priya")

        controller.stop()
        #expect(!controller.isTranscribing)
        controller.clearTranscript()
        #expect(controller.speakers.isEmpty)
    }

    /// What was said right before Stop, and a second session, must both arrive.
    @Test func stopKeepsTheLastWordsAndStartWorksAgain() async throws {
        controller.giveConsent()
        await controller.start()
        try await Task.sleep(for: .seconds(1))  // 20 s of the recording; the model may still be loading
        controller.stop()
        try await wait { !controller.lines.isEmpty }

        controller.clearTranscript()
        await controller.start()
        try await wait { !controller.lines.isEmpty }
        controller.stop()
    }

    @Test func losingTheMicrophoneEndsTheSession() async throws {
        controller.giveConsent()
        await controller.start()
        microphone.onCaptureLost()
        #expect(!controller.isTranscribing)
    }
}
