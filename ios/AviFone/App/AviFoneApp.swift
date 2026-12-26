import SwiftUI

@main
struct AviFoneApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView(listen: model.listen, transcription: model.transcription)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            model.sceneChanged(isActive: phase == .active)
        }
    }
}
