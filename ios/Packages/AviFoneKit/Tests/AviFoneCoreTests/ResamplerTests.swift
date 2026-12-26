import Foundation
import Testing
@testable import AviFoneCore

struct ResamplerTests {
    private func sine(_ hz: Double, rate: Int, seconds: Double, amplitude: Double = 0.5) -> [Float] {
        (0..<Int(Double(rate) * seconds)).map { Float(amplitude * sin(2 * .pi * hz * Double($0) / Double(rate))) }
    }

    private func rmsDb(_ x: some Collection<Float>) -> Double {
        10 * log10(max(x.reduce(0.0) { $0 + Double($1 * $1) } / Double(x.count), 1e-12))
    }

    private func zeroCrossingFrequency(_ x: ArraySlice<Float>, rate: Int) -> Double {
        let crossings = zip(x, x.dropFirst()).count { ($0 < 0) != ($1 < 0) }
        return Double(crossings) / 2 / (Double(x.count) / Double(rate))
    }

    @Test func keepsInBandToneFrequencyAndLevel() {
        var resampler = Resampler(inputRate: 48_000, outputRate: 16_000)
        let out = resampler.process(sine(1000, rate: 48_000, seconds: 1))
        #expect(abs(out.count - 16_000) <= 40)
        let steady = out[400..<(out.count - 400)]
        #expect(abs(zeroCrossingFrequency(steady, rate: 16_000) - 1000) < 5)
        #expect(abs(rmsDb(steady) - rmsDb(sine(1000, rate: 16_000, seconds: 1))) < 0.5)
    }

    @Test func rejectsToneAboveNewNyquist() {
        // 12 kHz can't exist at 16 kHz; without filtering it would alias to 4 kHz.
        var resampler = Resampler(inputRate: 48_000, outputRate: 16_000)
        let out = resampler.process(sine(12_000, rate: 48_000, seconds: 1))
        #expect(rmsDb(out[400..<(out.count - 400)]) < -50)
    }

    @Test func streamingInBlocksMatchesOneShot() {
        let input = sine(440, rate: 48_000, seconds: 0.5)
        var whole = Resampler(inputRate: 48_000, outputRate: 16_000)
        var streaming = Resampler(inputRate: 48_000, outputRate: 16_000)
        let expected = whole.process(input)
        let joined = stride(from: 0, to: input.count, by: 997).flatMap { start in
            streaming.process(input[start..<min(start + 997, input.count)])
        }
        #expect(joined.count == expected.count)
        #expect(zip(joined, expected).allSatisfy { abs($0 - $1) < 1e-5 })
    }

    @Test func handlesNonIntegerRatio() {
        var resampler = Resampler(inputRate: 44_100, outputRate: 16_000)
        let out = resampler.process(sine(1000, rate: 44_100, seconds: 1))
        #expect(abs(out.count - 16_000) <= 40)
        #expect(abs(zeroCrossingFrequency(out[400..<(out.count - 400)], rate: 16_000) - 1000) < 5)
    }
}
