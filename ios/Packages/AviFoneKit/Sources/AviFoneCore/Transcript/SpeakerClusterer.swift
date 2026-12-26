/// Online speaker clustering for a handful of voices.
///
/// Each utterance's speaker embedding is compared (cosine similarity) with the running mean of
/// every known speaker. A match at or above `threshold` joins that speaker; otherwise a new
/// speaker is started, or (once `maxSpeakers` exist) the closest one is used. Only a real match
/// moves a speaker's mean: utterances shorter than `minUpdateSeconds` are labelled but skipped,
/// because short embeddings are noisy, and so is a voice that was merely given to the closest
/// speaker.
///
/// The default threshold comes from the model evaluation: with NeMo SpeakerNet, same-speaker
/// similarity was >= 0.81 and different-speaker <= 0.35.
public struct SpeakerClusterer: Sendable {
    public static let labels = ["S1", "S2", "S3", "S4"]

    private struct Speaker {
        let label: String
        var mean: [Float]
        var count: Int
    }

    private let threshold: Float
    private let maxSpeakers: Int
    private let minUpdateSeconds: Double
    private var speakers: [Speaker] = []
    /// Labels ever handed out, so a merged-away label is never given to a new voice.
    private var usedLabels: Set<String> = []

    public init(threshold: Float = 0.55, maxSpeakers: Int = labels.count, minUpdateSeconds: Double = 1) {
        self.threshold = threshold
        self.maxSpeakers = maxSpeakers
        self.minUpdateSeconds = minUpdateSeconds
    }

    public var speakerCount: Int { speakers.count }

    public mutating func assign(_ embedding: [Float], durationSeconds: Double) -> String {
        let e = Self.normalized(embedding)
        let scored = speakers.indices.map { (index: $0, similarity: Self.cosine(e, speakers[$0].mean)) }
        let best = scored.max { $0.similarity < $1.similarity }

        if let best, best.similarity >= threshold {
            if durationSeconds >= minUpdateSeconds {
                let count = Float(speakers[best.index].count)
                for i in e.indices {
                    speakers[best.index].mean[i] = (speakers[best.index].mean[i] * count + e[i]) / (count + 1)
                }
                speakers[best.index].count += 1
            }
            return speakers[best.index].label
        }
        if speakers.count < maxSpeakers, let label = Self.labels.first(where: { !usedLabels.contains($0) }) {
            speakers.append(Speaker(label: label, mean: e, count: 1))
            usedLabels.insert(label)
            return label
        }
        return best.map { speakers[$0.index].label } ?? Self.labels[0]
    }

    /// Folds `from` into `into`: future speech that sounds like either goes to `into`.
    public mutating func merge(_ from: String, into: String) {
        guard from != into,
              let source = speakers.firstIndex(where: { $0.label == from }),
              let target = speakers.firstIndex(where: { $0.label == into }) else { return }
        let a = Float(speakers[target].count), b = Float(speakers[source].count)
        for i in speakers[target].mean.indices {
            speakers[target].mean[i] = (speakers[target].mean[i] * a + speakers[source].mean[i] * b) / (a + b)
        }
        speakers[target].count += speakers[source].count
        speakers.remove(at: source)
    }

    private static func normalized(_ v: [Float]) -> [Float] {
        let norm = max(v.reduce(0) { $0 + $1 * $1 }.squareRoot(), 1e-9)
        return v.map { $0 / norm }
    }

    /// `a` is already unit length.
    private static func cosine(_ a: [Float], _ b: [Float]) -> Float {
        var dot: Float = 0, nb: Float = 0
        for i in a.indices {
            dot += a[i] * b[i]
            nb += b[i] * b[i]
        }
        return dot / max(nb.squareRoot(), 1e-9)
    }
}
