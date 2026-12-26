import AppIntents
import SwiftUI
import WidgetKit

@main
struct AviFoneWidgets: WidgetBundle {
    var body: some Widget {
        AudioLiveActivity()
    }
}

/// Shows that the microphone is on, with a Stop button, on the Lock Screen and in the Dynamic Island.
struct AudioLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AudioActivityAttributes.self) { context in
            HStack(spacing: 12) {
                Image(systemName: context.state.symbol)
                    .font(.title2)
                    .foregroundStyle(.tint)
                Labels(state: context.state)
                Spacer()
                StopButton()
            }
            .padding()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: context.state.symbol)
                        .font(.title2)
                        .foregroundStyle(.tint)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.center) { Labels(state: context.state) }
                DynamicIslandExpandedRegion(.trailing) { StopButton() }
            } compactLeading: {
                Image(systemName: context.state.symbol).foregroundStyle(.tint)
            } compactTrailing: {
                Image(systemName: context.state.paused ? "pause.fill" : "mic.fill").foregroundStyle(.orange)
            } minimal: {
                Image(systemName: context.state.symbol).foregroundStyle(.tint)
            }
        }
    }
}

private struct Labels: View {
    let state: AudioActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(state.title).font(.headline)
            Text(state.detail).font(.subheadline).foregroundStyle(.secondary)
        }
        .lineLimit(1)
    }
}

private struct StopButton: View {
    var body: some View {
        Button("Stop", systemImage: "stop.fill", intent: StopAudioIntent())
            .labelStyle(.iconOnly)
            .tint(.red)
    }
}
