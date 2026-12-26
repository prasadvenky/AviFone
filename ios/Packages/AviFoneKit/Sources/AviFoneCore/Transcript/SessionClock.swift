import Foundation

/// Maps positions on a running sample count to wall-clock time. The two drift apart whenever the
/// microphone pauses (a phone call), so the mapping is corrected as audio arrives.
public struct SessionClock: Sendable {
    /// Smaller differences are just delivery jitter.
    private static let tolerance: TimeInterval = 1
    private let sampleRate: Double
    private var anchors: [(sample: Int, date: Date)]

    public init(sampleRate: Double, sample: Int, date: Date) {
        self.sampleRate = sampleRate
        anchors = [(sample, date)]
    }

    /// `count` samples starting at position `sample` had been received by `date`.
    public mutating func received(_ count: Int, at sample: Int, by date: Date) {
        let start = date.addingTimeInterval(-Double(count) / sampleRate)
        if start.timeIntervalSince(self.date(of: sample)) > Self.tolerance { anchors.append((sample, start)) }
    }

    public func date(of sample: Int) -> Date {
        let anchor = anchors.last { $0.sample <= sample } ?? anchors[0]
        return anchor.date.addingTimeInterval(Double(sample - anchor.sample) / sampleRate)
    }
}
