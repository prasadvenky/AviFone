import AVFAudio

/// The output that microphone sound may be played on.
struct Headphones: Equatable {
    let id: String
    let name: String
    let isBluetooth: Bool

    private static let wired: Set<AVAudioSession.Port> = [.headphones, .usbAudio]
    private static let bluetooth: Set<AVAudioSession.Port> = [.bluetoothA2DP, .bluetoothLE, .bluetoothHFP]

    /// The headphones that sound currently goes to, if any.
    static func current(in session: AVAudioSession = .sharedInstance()) -> Headphones? {
        #if DEBUG && targetEnvironment(simulator)
        if DemoOptions.fakeHeadphones { return Headphones(id: "demo", name: "Demo headphones", isBluetooth: false) }
        #endif
        return session.currentRoute.outputs
            .first { wired.contains($0.portType) || bluetooth.contains($0.portType) }
            .map { Headphones(id: $0.uid, name: $0.portName, isBluetooth: bluetooth.contains($0.portType)) }
    }
}
