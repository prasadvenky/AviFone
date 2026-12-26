import AVFAudio

/// What the transcription needs from the microphone; a recording stands in for it in tests.
@MainActor
protocol Microphone: AnyObject {
    var reader: any SampleReader { get }
    /// Returns why it couldn't start, or nil.
    func startCapture() async -> String?
    func stopCapture()
    /// Called when capture ended without `stopCapture()`.
    var onCaptureLost: () -> Void { get set }
}

extension ListenController: Microphone {
    var reader: any SampleReader { engine }
}

#if DEBUG && targetEnvironment(simulator)
/// Launch options for trying the app in the simulator, which has neither headphones nor a
/// dependable microphone.
enum DemoOptions {
    /// `-DemoHeadphones YES`: pretend headphones are connected (nothing is played).
    static let fakeHeadphones = UserDefaults.standard.bool(forKey: "DemoHeadphones")
    /// `-DemoRecording /path/to.wav`: transcribe this file instead of the microphone.
    static let recording = UserDefaults.standard.string(forKey: "DemoRecording").map { URL(filePath: $0) }
}

/// Plays a recording into the transcription at normal speed, or faster.
final class RecordedMicrophone: Microphone {
    let reader: any SampleReader
    var onCaptureLost: () -> Void = {}

    init(_ file: URL, speed: Double = 1) throws {
        let audio = try AVAudioFile(forReading: file)
        let frames = AVAudioFrameCount(audio.length)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: frames) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try audio.read(into: buffer)
        let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
        reader = Reader(samples: samples, sampleRate: audio.processingFormat.sampleRate, speed: speed)
    }

    func startCapture() async -> String? {
        (reader as? Reader)?.start()
        return nil
    }

    func stopCapture() {}

    private final class Reader: SampleReader, @unchecked Sendable {
        let sampleRate: Double
        let droppedSamples = 0
        private let samples: [Float]
        private let speed: Double
        private let lock = NSLock()
        private var started = ContinuousClock.now
        private var position = 0

        init(samples: [Float], sampleRate: Double, speed: Double) {
            self.samples = samples
            self.sampleRate = sampleRate
            self.speed = speed
        }

        func start() {
            lock.withLock {
                started = .now
                position = 0
            }
        }

        func read() -> [Float] {
            lock.withLock {
                let elapsed = (ContinuousClock.now - started) / .seconds(1)
                let end = min(samples.count, Int(elapsed * speed * sampleRate))
                defer { position = max(position, end) }
                return Array(samples[position..<max(position, end)])
            }
        }
    }
}
#endif
