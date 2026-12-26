import ActivityKit
import os

/// Keeps the Live Activity in step with the microphone. It is only an indicator: without it (it
/// can be turned off in Settings) everything works the same.
@MainActor
final class AudioActivity {
    typealias State = AudioActivityAttributes.ContentState
    private nonisolated static let log = Logger(subsystem: "AviFone", category: "Activity")

    private var shown: State?
    /// Updates are asynchronous; the chain keeps them in order.
    private var last: Task<Void, Never>?

    init() {
        enqueue { await Self.endAll() }  // left over from a previous run that was killed
    }

    /// nil removes it.
    func show(_ state: State?) {
        guard state != shown else { return }
        shown = state
        enqueue {
            guard let state else { return await Self.endAll() }
            let content = ActivityContent(state: state, staleDate: nil)
            if let activity = Activity<AudioActivityAttributes>.activities.first(where: { $0.activityState == .active }) {
                await activity.update(content)
            } else if ActivityAuthorizationInfo().areActivitiesEnabled {
                do {
                    _ = try Activity.request(attributes: AudioActivityAttributes(), content: content)
                } catch {
                    Self.log.warning("No Live Activity: \(error)")  // e.g. not in the foreground
                }
            }
        }
    }

    private func enqueue(_ work: @escaping @Sendable () async -> Void) {
        let previous = last
        last = Task {
            await previous?.value
            await work()
        }
    }

    private nonisolated static func endAll() async {
        for activity in Activity<AudioActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
}
