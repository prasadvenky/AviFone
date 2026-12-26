import AviFoneCore
import Foundation
import Testing

struct SessionClockTests {
    private let start = Date(timeIntervalSince1970: 1000)

    @Test func countsFromTheSessionStart() {
        var clock = SessionClock(sampleRate: 100, sample: 500, date: start)
        clock.received(100, at: 500, by: start + 1.3)  // a little late: jitter
        #expect(clock.date(of: 500) == start)
        #expect(clock.date(of: 700) == start + 2)
    }

    @Test func skipsOverAPauseInTheAudio() {
        var clock = SessionClock(sampleRate: 100, sample: 0, date: start)
        clock.received(100, at: 0, by: start + 1)
        clock.received(100, at: 100, by: start + 62)  // a minute without audio
        #expect(clock.date(of: 50) == start + 0.5)
        #expect(clock.date(of: 150) == start + 61.5)
    }
}
