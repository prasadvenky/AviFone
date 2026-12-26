import AudioCore
import AudioToolbox

/// Where the transcription gets its samples from. Reading never blocks; one reader at a time.
protocol SampleReader: Sendable {
    /// 0 while nothing has been recorded yet.
    var sampleRate: Double { get }
    /// Samples lost since launch because nobody read them in time.
    var droppedSamples: Int { get }
    /// Everything recorded since the last call, as mono samples.
    func read() -> [Float]
}

/// Swift face of the C++ engine that owns the microphone. The engine locks internally, and its
/// settings are atomics, so it can be used from any thread.
final class AudioEngine: SampleReader, @unchecked Sendable {
    private let handle = avf_engine_create()

    deinit { avf_engine_destroy(handle) }

    /// Opens, changes or closes the stream. After an error nothing is open. The caller has
    /// already configured the audio session; `sampleRate` is the session's.
    func setModes(listen: Bool, capture: Bool, sampleRate: Double) -> OSStatus {
        avf_engine_set_modes(handle, listen, capture, sampleRate)
    }

    func setVolume(gain: Float) { avf_engine_set_volume(handle, gain) }

    func setNoiseReduction(_ enabled: Bool, strength: Float) {
        avf_engine_set_noise_reduction(handle, enabled, strength)
    }

    /// Takes effect with the next audio buffer, unlike `setVolume`, which fades.
    func setMuted(_ muted: Bool) { avf_engine_set_muted(handle, muted) }

    /// Reading resets the peak level, so there must be only one caller.
    func stats() -> AVFStats { avf_engine_stats(handle) }

    // MARK: SampleReader

    var sampleRate: Double { avf_engine_capture_sample_rate(handle) }
    var droppedSamples: Int { Int(avf_engine_capture_dropped(handle)) }

    func read() -> [Float] {
        var samples: [Float] = []
        let block = 4096
        while true {
            let piece = [Float](unsafeUninitializedCapacity: block) { buffer, count in
                count = Int(avf_engine_read_capture(handle, buffer.baseAddress!, Int32(block)))
            }
            if piece.isEmpty { return samples }
            samples += piece
        }
    }
}
