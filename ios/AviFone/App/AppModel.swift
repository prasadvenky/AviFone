import AviFoneCore
import Foundation
import LocalAI
import SpeechEngine

/// Everything that lives as long as the app. Closing a screen, or locking the phone, stops
/// neither feature.
@MainActor
final class AppModel {
    let listen = ListenController()
    let transcription: TranscriptionController

    init() {
        transcription = TranscriptionController(
            microphone: Self.microphone(or: listen),
            speechModels: SpeechModelManager(root: ModelStorage.directory("speech")),
            localModels: LocalModelManager(directory: ModelStorage.directory("llm")),
            files: SpeechModelFiles(
                bundled: Bundle.main.resourceURL!.appending(path: "models"),
                downloaded: ModelStorage.directory("speech")))
        StopAudioIntent.stop = { [listen, transcription] in
            transcription.stop()
            listen.stopAll()
        }
    }

    private static func microphone(or listen: ListenController) -> any Microphone {
        #if DEBUG && targetEnvironment(simulator)
        if let recording = DemoOptions.recording, let microphone = try? RecordedMicrophone(recording) { return microphone }
        #endif
        return listen
    }

    /// The app came to, or left, the foreground.
    func sceneChanged(isActive: Bool) {
        if isActive { listen.appBecameActive() }
        transcription.sceneChanged(isActive: isActive)
    }
}
