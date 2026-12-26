import AudioCore
import Foundation
import Testing

/// Drives the real-time signal path without audio hardware.
struct LiveKernelTests {
    private static let rate = 48_000.0

    private final class Kernel {
        let ref = avf_kernel_create(LiveKernelTests.rate)
        deinit { avf_kernel_destroy(ref) }

        /// Processes `input` in 128-frame blocks, like the hardware does.
        func process(_ input: [Float]) -> [Float] {
            var output = [Float](repeating: .nan, count: input.count)
            input.withUnsafeBufferPointer { source in
                output.withUnsafeMutableBufferPointer { destination in
                    for start in stride(from: 0, to: input.count, by: 128) {
                        let n = Int32(min(128, input.count - start))
                        avf_kernel_process(ref, source.baseAddress! + start, n, destination.baseAddress! + start, n)
                    }
                }
            }
            return output
        }

        func readCapture(_ count: Int) -> [Float] {
            var out = [Float](repeating: 0, count: count)
            let n = avf_kernel_read_capture(ref, &out, Int32(count))
            return Array(out.prefix(Int(n)))
        }
    }

    private func sine(_ hz: Double, seconds: Double, amplitude: Float) -> [Float] {
        (0..<Int(Self.rate * seconds)).map { amplitude * Float(sin(2 * .pi * hz * Double($0) / Self.rate)) }
    }

    private func noise(seconds: Double, amplitude: Float) -> [Float] {
        var seed: UInt32 = 1
        return (0..<Int(Self.rate * seconds)).map { _ in
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return amplitude * (Float(seed) / Float(UInt32.max) * 2 - 1)
        }
    }

    private func db(_ x: ArraySlice<Float>) -> Double {
        10 * log10(max(x.reduce(0.0) { $0 + Double($1 * $1) } / Double(x.count), 1e-12))
    }

    @Test func passesSoundThroughUnchangedOnceTheGainHasSettled() {
        let kernel = Kernel()
        avf_kernel_set_volume(kernel.ref, 1)
        let input = sine(1000, seconds: 1, amplitude: 0.3)
        let output = kernel.process(input)
        #expect(abs(output[10]) < 0.02, "fades in from silence")
        // No delay at all: the same sample index comes out.
        for i in 40_000..<41_000 { #expect(abs(output[i] - input[i]) < 1e-3) }
    }

    @Test func limiterKeepsLoudSoundBelowFullScale() {
        let kernel = Kernel()
        avf_kernel_set_volume(kernel.ref, 4)  // +12 dB
        let peak = kernel.process(sine(440, seconds: 1, amplitude: 1)).map(abs).max()!
        #expect(peak <= 0.951 && peak > 0.9)
    }

    @Test func muteIsImmediate() {
        let kernel = Kernel()
        avf_kernel_set_volume(kernel.ref, 1)
        let tone = sine(440, seconds: 0.5, amplitude: 0.5)
        _ = kernel.process(tone)
        avf_kernel_set_muted(kernel.ref, true)
        #expect(kernel.process(tone).allSatisfy { $0 == 0 })
    }

    @Test func reducerQuietsSteadyNoiseButKeepsLouderSound() {
        let kernel = Kernel()
        avf_kernel_set_volume(kernel.ref, 1)
        avf_kernel_set_noise_reduction(kernel.ref, true, 1)
        let hiss = noise(seconds: 6, amplitude: 0.01)
        let quieted = kernel.process(hiss)
        let reduction = db(quieted.suffix(48_000)) - db(hiss.suffix(48_000))
        #expect(reduction < -9, "steady noise only dropped by \(reduction) dB")

        let voice = sine(1000, seconds: 0.5, amplitude: 0.3)
        let kept = kernel.process(voice)
        #expect(abs(db(kept.suffix(12_000)) - db(voice.suffix(12_000))) < 1)
    }

    @Test func reducerRemovesRumble() {
        let kernel = Kernel()
        avf_kernel_set_volume(kernel.ref, 1)
        avf_kernel_set_noise_reduction(kernel.ref, true, 1)
        let rumble = sine(40, seconds: 1, amplitude: 0.3)
        #expect(db(kernel.process(rumble).suffix(24_000)) - db(rumble.suffix(24_000)) < -20)
    }

    @Test func captureIsRawAndUnaffectedByVolume() {
        let kernel = Kernel()
        avf_kernel_set_volume(kernel.ref, 0)
        avf_kernel_set_capture(kernel.ref, true)
        let input = sine(500, seconds: 0.1, amplitude: 0.4)
        _ = kernel.process(input)
        #expect(kernel.readCapture(10_000) == input)
        #expect(kernel.readCapture(10).isEmpty)
        avf_kernel_set_capture(kernel.ref, false)
        _ = kernel.process(input)
        #expect(kernel.readCapture(10).isEmpty)
    }

    @Test func captureSurvivesWrapAroundAndCountsWhatItDrops() {
        let kernel = Kernel()
        avf_kernel_set_capture(kernel.ref, true)
        let block = noise(seconds: 1, amplitude: 0.5)
        for _ in 0..<25 {  // more than twice round the ring
            _ = kernel.process(block)
            #expect(kernel.readCapture(block.count) == block)
        }
        #expect(avf_kernel_capture_dropped(kernel.ref) == 0)
        for _ in 0..<12 { _ = kernel.process(block) }  // 12 s into a 10.9 s ring
        #expect(avf_kernel_capture_dropped(kernel.ref) == Int32(12 * 48_000 - 524_288))
    }

    @Test func missingInputBecomesSilence() {
        let kernel = Kernel()
        avf_kernel_set_volume(kernel.ref, 1)
        var out = [Float](repeating: .nan, count: 256)
        avf_kernel_process(kernel.ref, [Float](repeating: 0.1, count: 256), 0, &out, 256)
        #expect(out.allSatisfy { $0 == 0 })
    }
}
