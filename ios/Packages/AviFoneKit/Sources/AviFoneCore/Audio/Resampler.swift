import Foundation

/// Streaming windowed-sinc resampler (Blackman window), used to turn the engine's capture rate
/// (usually 48 kHz) into the 16 kHz mono that speech models expect. Feed it consecutive blocks;
/// it keeps the history needed across block boundaries.
public struct Resampler: Sendable {
    public let inputRate: Double
    public let outputRate: Double
    private let halfTaps: Int
    private let step: Double
    /// A little below the lower Nyquist, so downsampling doesn't alias.
    private let cutoff: Double
    private var buffer: [Float]
    private var position: Double

    public init(inputRate: Double, outputRate: Double, halfTaps: Int = 32) {
        self.inputRate = inputRate
        self.outputRate = outputRate
        self.halfTaps = halfTaps
        step = inputRate / outputRate
        cutoff = min(1, outputRate / inputRate) * 0.92
        buffer = [Float](repeating: 0, count: halfTaps)  // zeros act as history for the first outputs
        position = Double(halfTaps)
    }

    public mutating func process(_ input: some Collection<Float>) -> [Float] {
        if inputRate == outputRate { return Array(input) }
        buffer.append(contentsOf: input)

        var out: [Float] = []
        out.reserveCapacity(max(0, Int((Double(buffer.count) - position) / step)) + 1)
        buffer.withUnsafeBufferPointer { samples in
            while position + Double(halfTaps) < Double(samples.count) {
                out.append(interpolate(samples, at: position))
                position += step
            }
        }

        // Drop input that no future output can reach.
        let consumed = Int(position) - halfTaps
        if consumed > 0 {
            buffer.removeFirst(consumed)
            position -= Double(consumed)
        }
        return out
    }

    private func interpolate(_ samples: UnsafeBufferPointer<Float>, at t: Double) -> Float {
        let center = Int(t)
        var sum = 0.0
        for k in (center - halfTaps + 1)...(center + halfTaps) {
            sum += Double(samples[k]) * kernel(t - Double(k))
        }
        return Float(sum)
    }

    private func kernel(_ distance: Double) -> Double {
        let x = distance / Double(halfTaps)
        if x <= -1 || x >= 1 { return 0 }
        let window = 0.42 + 0.5 * cos(.pi * x) + 0.08 * cos(2 * .pi * x)
        let arg = Double.pi * cutoff * distance
        return cutoff * (arg == 0 ? 1 : sin(arg) / arg) * window
    }
}
