import AudioCore
import SwiftUI

struct ListenView: View {
    @Bindable var controller: ListenController

    var body: some View {
        Form {
            headphones
            Section {
                PrimaryActionButton(
                    title: controller.isListening ? "Stop listening" : "Start listening",
                    systemImage: "headphones", isRunning: controller.isListening
                ) {
                    if controller.isListening { controller.stop() } else { Task { await controller.start() } }
                }
                .disabled(!controller.isListening && controller.headphones == nil)
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    if let message = controller.message { ErrorText(message) }
                    if controller.isListening {
                        Text("Keeps listening with the screen locked. Stop it here or on the Lock Screen.")
                    }
                }
            }
            volume
            noiseReduction
            if let stats = controller.stats { audioPath(stats) }
        }
        .navigationTitle("Listen")
    }

    private var headphones: some View {
        Section {
            Label(
                controller.headphones?.name ?? "No headphones connected",
                systemImage: controller.headphones == nil ? "headphones.slash" : "headphones")
        } footer: {
            if let headphones = controller.headphones {
                if headphones.isBluetooth {
                    Text("Bluetooth adds 100–300 ms of delay that no app can remove. Use wired or USB-C headphones for the lowest latency.")
                }
            } else {
                Text("Connect wired or USB-C headphones. Playing the microphone through the speaker would cause feedback, so it's disabled.")
            }
        }
    }

    private var volume: some View {
        Section {
            LabeledContent("Volume", value: volumeText)
            Slider(value: $controller.volume) { Text("Volume") }
                .accessibilityValue(volumeText)
            if let stats = controller.stats { LevelMeter(title: "Mic level", decibels: stats.engine.inputLevelDb) }
        }
    }

    private var volumeText: String {
        controller.volume <= 0 ? "Muted" : decibels(ListenController.decibels(controller.volume), signed: true)
    }

    private var noiseReduction: some View {
        Section {
            Toggle("Reduce ambient sound", isOn: $controller.noiseReduction.animation())
            if controller.noiseReduction {
                let strength = controller.noiseReductionStrength.formatted(.percent.precision(.fractionLength(0)))
                LabeledContent("Strength", value: strength)
                Slider(value: $controller.noiseReductionStrength) { Text("Strength") }
                    .accessibilityValue(strength)
                if let stats = controller.stats {
                    LabeledContent("Currently reducing by", value: decibels(-stats.engine.reductionDb))
                }
            }
        } footer: {
            Text("Cuts rumble and quiets steady background noise. Adds no delay.")
        }
    }

    private func audioPath(_ stats: ListenController.Stats) -> some View {
        Section("Audio path") {
            LabeledContent(
                "Latency (estimated)",
                value: "\((stats.latency * 1000).formatted(.number.precision(.fractionLength(1)))) ms")
            LabeledContent("Sample rate", value: "\(Int(stats.engine.sampleRate)) Hz")
            LabeledContent("Buffer", value: "\(stats.engine.ioBufferFrames) frames")
            LabeledContent("Glitches", value: "\(stats.engine.outputGlitches) output, \(stats.engine.inputUnderflows) input")
        }
        .monospacedDigit()
    }

    private func decibels(_ value: Float, signed: Bool = false) -> String {
        "\(value.formatted(.number.precision(.fractionLength(0)).sign(strategy: signed ? .always(includingZero: false) : .automatic))) dB"
    }
}
