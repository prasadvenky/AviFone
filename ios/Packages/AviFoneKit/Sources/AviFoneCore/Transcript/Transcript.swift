import Foundation

public struct TranscriptLine: Hashable, Identifiable, Sendable {
    public let id: Int
    public let speaker: String
    public let text: String
    public let start: Date
    public let end: Date
    /// `text` with punctuation fixed and hesitations removed, once the local model has done it.
    public var cleaned: String?
}

/// Rolling, memory-only transcript of the last `window` seconds of conversation.
public struct Transcript: Sendable {
    public static let defaultWindow: TimeInterval = 15 * 60

    public private(set) var lines: [TranscriptLine] = []
    private let window: TimeInterval
    private var nextID = 0

    public init(window: TimeInterval = defaultWindow) {
        self.window = window
    }

    public mutating func add(speaker: String, text: String, start: Date, end: Date) {
        let line = TranscriptLine(id: nextID, speaker: speaker, text: text, start: start, end: end)
        nextID += 1
        let index = lines.lastIndex { $0.start <= start }.map { $0 + 1 } ?? 0
        lines.insert(line, at: index)
    }

    /// Drops lines that ended more than the window before `now`. Returns true if any were dropped.
    public mutating func prune(now: Date) -> Bool {
        let before = lines.count
        lines.removeAll { $0.end < now - window }
        return lines.count != before
    }

    /// Attaches a cleaned version; does nothing if the line is gone by now.
    public mutating func setCleaned(_ cleaned: String, for id: Int) {
        guard let index = lines.firstIndex(where: { $0.id == id }) else { return }
        lines[index].cleaned = cleaned
    }

    public mutating func clear() {
        lines.removeAll()
    }

    /// "[10:42] Priya: text" lines for the summary prompt, with merges and names applied.
    public func promptText(speakers: SpeakerRegistry) -> String {
        let clock = Date.VerbatimFormatStyle(
            format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
            timeZone: .current, calendar: Calendar(identifier: .gregorian))
        return lines
            .map { "[\($0.start.formatted(clock))] \(speakers.speaker($0.speaker).name): \($0.text)" }
            .joined(separator: "\n")
    }
}
