import Foundation

/// Who a speaker label currently stands for.
public struct Speaker: Hashable, Identifiable, Sendable {
    public let label: String
    public let name: String
    public let colorIndex: Int
    public var id: String { label }

    public init(label: String, name: String, colorIndex: Int) {
        self.label = label
        self.name = name
        self.colorIndex = colorIndex
    }
}

/// Display identity of each speaker label (S1...S4) produced by the on-device clusterer:
/// user-chosen names, colors, and merges ("S3 is really S1"), applied to past and future lines.
public struct SpeakerRegistry: Sendable {
    private var names: [String: String] = [:]
    /// Merged-away label -> label it now means.
    private var aliases: [String: String] = [:]

    public init() {}

    /// Follows merges, so old transcript lines show their current speaker.
    public func resolve(_ label: String) -> String {
        var current = label
        for _ in SpeakerClusterer.labels {
            guard let next = aliases[current] else { return current }
            current = next
        }
        return current
    }

    public func speaker(_ label: String) -> Speaker {
        let target = resolve(label)
        return Speaker(
            label: target,
            name: names[target] ?? "Speaker \(target.trimmingPrefix("S"))",
            colorIndex: SpeakerClusterer.labels.firstIndex(of: target) ?? 0)
    }

    /// A blank name restores the default one.
    public mutating func rename(_ label: String, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        names[resolve(label)] = trimmed.isEmpty ? nil : trimmed
    }

    /// Treats `from` as the same person as `into`. Returns the resolved labels so the clusterer
    /// can merge its voice models too, or nil if they already are the same.
    public mutating func merge(_ from: String, into: String) -> (source: String, target: String)? {
        let source = resolve(from), target = resolve(into)
        if source == target { return nil }
        aliases[source] = target
        names[source] = nil
        return (source, target)
    }
}
