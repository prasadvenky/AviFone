@testable import AviFone
import Testing

@MainActor
struct ListenControllerTests {
    @Test func volumeSliderIsInDecibels() {
        #expect(ListenController.gain(0) == 0)
        #expect(abs(ListenController.decibels(1) - 12) < 0.001)
        #expect(abs(ListenController.gain(40.0 / 52) - 1) < 0.001, "0 dB leaves the sound as it is")
        #expect(ListenController.gain(0.2) < ListenController.gain(0.3))
    }

    @Test func liveActivityDescribesWhatIsRunning() {
        typealias State = AudioActivityAttributes.ContentState
        #expect(State(listening: true, transcribing: false, output: "Buds").detail == "Microphone → Buds")
        #expect(State(listening: true, transcribing: true).title == "Listening and transcribing")
        #expect(State(listening: false, transcribing: true).title == "Transcribing")
        #expect(State(listening: true, transcribing: true, paused: true).title == "Paused")
    }
}
