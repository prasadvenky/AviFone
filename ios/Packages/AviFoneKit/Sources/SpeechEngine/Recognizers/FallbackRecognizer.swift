/// Runs `primary`, and when it throws, gives the same utterance to a fallback so no speech is
/// lost. The primary is then left alone for `retryAfter` before it is tried again. The fallback
/// is loaded on first need. `onFallback` reports each change between the two: the reason for
/// switching to the fallback, or nil when the primary works again.
final class FallbackRecognizer: TextRecognizer {
    var modelID: String { primary.modelID }
    /// The caller cuts audio before it is known who decodes it, so use what suits every fallback.
    let preRollSeconds = 0.0
    var maxSegmentSeconds: Double { min(primary.maxSegmentSeconds, LocalTranscriber.maxSegmentSeconds) }

    private let primary: any TextRecognizer
    private let retryAfter: Duration
    private let now: () -> ContinuousClock.Instant
    private let onFallback: ((any Error)?) -> Void
    private let makeFallback: () throws -> any TextRecognizer
    private var fallback: (any TextRecognizer)?
    private var retryAt: ContinuousClock.Instant?

    init(
        _ primary: any TextRecognizer,
        retryAfter: Duration = .seconds(30),
        now: @escaping () -> ContinuousClock.Instant = { .now },
        onFallback: @escaping ((any Error)?) -> Void = { _ in },
        makeFallback: @escaping () throws -> any TextRecognizer
    ) {
        self.primary = primary
        self.retryAfter = retryAfter
        self.now = now
        self.onFallback = onFallback
        self.makeFallback = makeFallback
    }

    func transcribe(_ samples: [Float]) throws -> String {
        if retryAt.map({ now() >= $0 }) ?? true {
            do {
                let text = try primary.transcribe(samples)
                if retryAt != nil { onFallback(nil) }
                retryAt = nil
                return text
            } catch {
                if retryAt == nil { onFallback(error) }
                retryAt = now() + retryAfter
            }
        }
        let standIn = try fallback ?? makeFallback()
        fallback = standIn
        return try standIn.transcribe(samples)
    }
}
