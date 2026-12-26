import AudioCore
import AVFAudio
import Observation
import os

/// App-wide owner of the audio session and the microphone. The `audio` background mode keeps it
/// running with the screen locked; `AudioActivity` shows that on the Lock Screen.
///
/// Two independent features share the one microphone stream: headphone pass-through
/// (`isListening`) and raw samples for the transcription (`isCapturing`).
@MainActor
@Observable
final class ListenController {
    private static let log = Logger(subsystem: "AviFone", category: "Audio")
    private static let noHeadphones = "Connect headphones to start"

    /// Headphone pass-through is on.
    private(set) var isListening = false
    /// Raw microphone capture for the transcription is on.
    private(set) var isCapturing = false
    /// iOS took the microphone away (a phone call, Siri); it continues when that ends.
    private(set) var isInterrupted = false
    private(set) var headphones: Headphones?
    private(set) var stats: Stats?
    private(set) var message: String?

    /// Slider position, 0...1.
    var volume: Float = 0.5 { didSet { applyVolume() } }
    var noiseReduction = false { didSet { applyNoiseReduction() } }
    var noiseReductionStrength: Float = 0.5 { didSet { applyNoiseReduction() } }

    struct Stats {
        var engine: AVFStats
        /// What iOS reports for the hardware, plus one buffer.
        var latency: TimeInterval
    }

    let engine = AudioEngine()
    /// Called when capture ended without `stopCapture()`: Stop on the Lock Screen, or a failure.
    @ObservationIgnored var onCaptureLost: () -> Void = {}

    @ObservationIgnored private let session = AVAudioSession.sharedInstance()
    @ObservationIgnored private let activity = AudioActivity()
    @ObservationIgnored private var openRoute: Route?
    @ObservationIgnored private var statsTask: Task<Void, Never>?

    /// The properties of the route that a running stream depends on.
    private struct Route: Equatable {
        var input: String?
        var output: String?
        var sampleRate: Double
    }

    init() {
        applyVolume()
        applyNoiseReduction()
        configureCategory()
        headphones = .current()
        observeSession()
    }

    // MARK: Actions

    /// Asks for the microphone if needed, then starts headphone pass-through.
    func start() async {
        guard await requestMicrophone() else { return }
        headphones = .current()
        guard headphones != nil else {
            message = Self.noHeadphones
            return
        }
        do {
            try open(listen: true, capture: isCapturing)
            message = nil
        } catch {
            Self.log.error("Couldn't start listening: \(error)")
            // The failed attempt closed the stream; bring capture back on its own.
            let capturing = isCapturing && (try? open(listen: false, capture: true)) != nil
            sessionChanged(listening: false, capturing: capturing)
            message = "Couldn't open the audio (\(error.localizedDescription))"
            return
        }
        sessionChanged(listening: true, capturing: isCapturing)
    }

    /// Stops headphone pass-through; capture, if on, keeps running.
    func stop() { stop(message: nil) }

    private func stop(message: String?) {
        change(listen: false, capture: isCapturing)
        if let message { self.message = message }
    }

    /// Turns on raw capture for the transcription, with or without headphones. Returns why it
    /// didn't work, or nil.
    func startCapture() async -> String? {
        guard await requestMicrophone() else { return message }
        return change(listen: isListening, capture: true) ? nil : message
    }

    func stopCapture() {
        guard isCapturing else { return }
        isCapturing = false  // first, so that this doesn't count as losing it
        change(listen: isListening, capture: false)
    }

    /// Stops everything (the Stop button on the Lock Screen).
    func stopAll() { change(listen: false, capture: false) }

    /// The app is on screen again: pick up an interruption whose end was never announced.
    func appBecameActive() {
        if isInterrupted { resume() }
        headphones = .current()
    }

    private func requestMicrophone() async -> Bool {
        if await AVAudioApplication.requestRecordPermission() { return true }
        message = "Microphone access is off. Turn it on in Settings > Apps > AviFone."
        return false
    }

    // MARK: Stream

    /// Moves to the given modes. If the stream can't be opened, both features end up off.
    @discardableResult
    private func change(listen: Bool, capture: Bool) -> Bool {
        do {
            try open(listen: listen, capture: capture)
            sessionChanged(listening: listen, capturing: capture)
            message = nil
            return true
        } catch {
            Self.log.error("Couldn't open the microphone: \(error)")
            sessionChanged(listening: false, capturing: false)
            message = "Couldn't open the microphone (\(error.localizedDescription))"
            return false
        }
    }

    private func open(listen: Bool, capture: Bool) throws {
        openRoute = nil
        isInterrupted = false
        guard listen || capture else {
            _ = engine.setModes(listen: false, capture: false, sampleRate: 0)
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            return
        }
        do {
            // The smallest buffer iOS grants while someone is listening; otherwise save power.
            try session.setPreferredIOBufferDuration(listen ? 128.0 / 48_000 : 0.02)
            // Synchronous on purpose, although Xcode warns about it: an asynchronous activation
            // would let a route change or Stop slip in halfway through opening the stream.
            try session.setActive(true)
            preferBuiltInMicrophone(keepHeadphones: listen)
            let status = engine.setModes(listen: listen, capture: capture, sampleRate: session.sampleRate)
            if status != noErr { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        } catch {
            _ = engine.setModes(listen: false, capture: false, sampleRate: 0)
            throw error
        }
        engine.setMuted(listen && !canPlay)
        openRoute = route(listening: listen)
    }

    /// The phone's own microphone hears the room; a headset's hears its wearer.
    private func preferBuiltInMicrophone(keepHeadphones: Bool) {
        guard let builtIn = session.availableInputs?.first(where: { $0.portType == .builtInMic }) else { return }
        try? session.setPreferredInput(builtIn)
        // Some USB headsets only work as a pair: better their microphone than no headphones.
        if keepHeadphones, Headphones.current() == nil { try? session.setPreferredInput(nil) }
    }

    private var canPlay: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if DemoOptions.fakeHeadphones { return false }  // it would come out of the Mac's speakers
        #endif
        return Headphones.current() != nil
    }

    private func route(listening: Bool) -> Route {
        Route(
            input: session.currentRoute.inputs.first?.uid,
            output: listening ? Headphones.current()?.id : nil,
            sampleRate: session.sampleRate)
    }

    /// Records the new state, and keeps the Lock Screen and the meters in step with it.
    private func sessionChanged(listening: Bool, capturing: Bool) {
        let lostCapture = isCapturing && !capturing
        isListening = listening
        isCapturing = capturing
        if listening {
            startStats()
        } else {
            statsTask?.cancel()
            statsTask = nil
            stats = nil
        }
        updateActivity()
        if lostCapture { onCaptureLost() }
    }

    private func updateActivity() {
        activity.show(
            isListening || isCapturing
                ? .init(listening: isListening, transcribing: isCapturing, paused: isInterrupted, output: headphones?.name)
                : nil)
    }

    private func startStats() {
        guard statsTask == nil else { return }
        statsTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                stats = Stats(
                    engine: engine.stats(),
                    latency: session.inputLatency + session.outputLatency + session.ioBufferDuration)
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    // MARK: Session events

    private func configureCategory() {
        do {
            // Measurement mode turns off iOS's own gain control and filtering. Bluetooth is for
            // output only: its microphone would drag playback down to phone-call quality.
            try session.setCategory(
                .playAndRecord, mode: .measurement, options: [.allowBluetoothA2DP, .mixWithOthers])
        } catch {
            Self.log.error("Couldn't configure the audio session: \(error)")
        }
    }

    private func observeSession() {
        let center = NotificationCenter.default
        // No queue: this must run at once, on whatever thread iOS uses. The microphone may never
        // reach the loudspeaker, or it howls.
        center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: nil) {
            [weak self, engine] _ in
            if Headphones.current() == nil { engine.setMuted(true) }
            Task { @MainActor in self?.routeChanged() }
        }
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: nil) {
            [weak self] notification in
            let type = (notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                .flatMap(AVAudioSession.InterruptionType.init)
            Task { @MainActor in
                if type == .began { self?.interrupted() } else { self?.resume() }
            }
        }
        center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: nil) {
            [weak self] _ in
            Task { @MainActor in
                self?.configureCategory()
                self?.reopen()
            }
        }
    }

    private func routeChanged() {
        headphones = .current()
        if isInterrupted { return }
        if isListening, headphones == nil {
            stop(message: Self.noHeadphones)  // capture carries on without headphones
        } else if let openRoute, openRoute != route(listening: isListening) {
            reopen()  // so the stream runs at the new device's native rate
        } else if isListening {
            engine.setMuted(!canPlay)
            updateActivity()
        }
    }

    private func reopen() {
        guard isListening || isCapturing else { return }
        _ = engine.setModes(listen: false, capture: false, sampleRate: 0)
        change(listen: isListening && Headphones.current() != nil, capture: isCapturing)
    }

    private func interrupted() {
        guard isListening || isCapturing else { return }
        _ = engine.setModes(listen: false, capture: false, sampleRate: 0)
        isInterrupted = true
        message = "Paused: iOS gave the microphone to something else"
        updateActivity()
    }

    private func resume() {
        guard isInterrupted else { return }
        do {
            try open(listen: isListening && Headphones.current() != nil, capture: isCapturing)
        } catch {
            // Still taken; the next time the app is opened tries again.
            isInterrupted = true
            return
        }
        let listening = isListening && Headphones.current() != nil
        message = isListening && !listening ? Self.noHeadphones : nil
        sessionChanged(listening: listening, capturing: isCapturing)
    }

    // MARK: Settings

    private func applyVolume() { engine.setVolume(gain: Self.gain(volume)) }

    private func applyNoiseReduction() { engine.setNoiseReduction(noiseReduction, strength: noiseReductionStrength) }

    /// Slider 0 = mute; otherwise -40 dB ... +12 dB on a perceptual (dB) scale.
    static func gain(_ position: Float) -> Float { position <= 0 ? 0 : pow(10, decibels(position) / 20) }

    static func decibels(_ position: Float) -> Float { -40 + 52 * position }
}
