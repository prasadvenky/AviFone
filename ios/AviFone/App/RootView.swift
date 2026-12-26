import SwiftUI

/// The three destinations. A badge marks a feature that is running while you're elsewhere.
struct RootView: View {
    private enum Destination { case listen, transcribe, settings }

    let listen: ListenController
    let transcription: TranscriptionController
    @State private var selected = Destination.listen

    var body: some View {
        TabView(selection: $selected) {
            Tab("Listen", systemImage: "headphones", value: .listen) {
                NavigationStack { ListenView(controller: listen) }
            }
            .badge(badge(listen.isListening, on: .listen))

            Tab("Transcribe", systemImage: "text.bubble", value: .transcribe) {
                NavigationStack { TranscribeView(controller: transcription) }
            }
            .badge(badge(transcription.isTranscribing, on: .transcribe))

            Tab("Settings", systemImage: "gearshape", value: .settings) {
                NavigationStack { SettingsView(controller: transcription) }
            }
        }
        // iOS suspends the app, and with it a download, when the screen locks.
        .onChange(of: transcription.isDownloading, initial: true) { _, downloading in
            UIApplication.shared.isIdleTimerDisabled = downloading
        }
    }

    private func badge(_ active: Bool, on destination: Destination) -> Text? {
        active && selected != destination ? Text("On") : nil
    }
}
