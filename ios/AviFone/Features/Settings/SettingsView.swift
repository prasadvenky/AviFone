import AviFoneCore
import LocalAI
import SpeechEngine
import SwiftUI

/// The speech model and its language, and the Local AI model.
struct SettingsView: View {
    @Bindable var controller: TranscriptionController

    var body: some View {
        Form {
            Section("Speech model") {
                ForEach(SpeechModelCatalog.all.filter { controller.speechModels.states[$0.id] != nil }) { model in
                    SpeechModelRow(model: model, controller: controller)
                }
            }
            Section {
                Picker("Language", selection: $controller.speechLanguage) {
                    ForEach(SpeechLanguage.allCases) { Text($0.displayName).tag($0) }
                }
            } footer: {
                Text("English suits Indian English. Detect lets Nemotron and Whisper decide per utterance, which also handles Hindi mixed with English. Moonshine tiny is English only, and Apple speech uses English when set to detect.")
            }
            Section("Local AI model") { LocalModelRow(controller: controller) }
            Section {
                LabeledContent("AviFone", value: Bundle.main.version)
            } header: {
                Text("About")
            } footer: {
                Text("Speech is transcribed on this device (Silero VAD, the speech model chosen above, NeMo SpeakerNet for speaker labels) and summarized on it. Audio and text never leave the device; there is no account and no cloud service.")
            }
        }
        .navigationTitle("Settings")
    }
}

/// One speech model: pick it, download or delete it, see its state.
private struct SpeechModelRow: View {
    let model: SpeechModel
    let controller: TranscriptionController
    @State private var confirmsDelete = false

    private var state: ModelState { controller.speechModels.states[model.id] ?? .probing }
    private var isSelected: Bool { controller.speechModel == model }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { controller.speechModel = model } label: {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.displayName).font(.body.weight(.medium))
                        Text(model.note).font(.subheadline).foregroundStyle(.secondary)
                        Text(status).font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                        if let warning = memoryWarning { ErrorText(warning) }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            if case .downloading(let bytes, let total) = state {
                ProgressView(value: Double(bytes), total: Double(max(total ?? 0, bytes, 1)))
            }
            action
        }
        .confirmationDialog("Delete \(model.displayName)?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { controller.speechModels.delete(model) }
        } message: {
            Text("About \(model.installedBytes.megabytes) will be freed. " + (isSelected
                ? "Transcription switches to \(SpeechModelCatalog.moonshineTiny.displayName) until it is downloaded again."
                : "It can be downloaded again at any time."))
        }
    }

    @ViewBuilder private var action: some View {
        HStack {
            Spacer()
            if state.isBusy {
                Button("Cancel") { controller.speechModels.cancel(model) }
            } else if state.canDownload {
                Button(downloadTitle) { controller.speechModels.download(model) }
            } else if state == .ready, !model.isBundled, !model.isSystem {
                Button("Delete", role: .destructive) { confirmsDelete = true }
            }
        }
        .buttonStyle(.borderless)
        .font(.subheadline)
    }

    private var downloadTitle: String {
        if case .notDownloaded(let have, _) = state, have > 0 { return "Resume download" }
        return model.isSystem ? "Download" : "Download \(model.downloadBytes.megabytes)"
    }

    private var status: String {
        let status = switch state {
        case .probing: "Checking this device…"
        case .ready where model.isBundled: "Included in the app."
        case .ready where model.isSystem: "Ready. Stored and updated by iOS."
        case .ready: "Downloaded · \(model.installedBytes.megabytes) in app storage."
        case .notDownloaded where model.isSystem: "iOS needs to download it once."
        case .notDownloaded(let have, _) where have > 0: "Partly downloaded (\(have.megabytes) of \(model.downloadBytes.megabytes))."
        case .notDownloaded: "Not downloaded (\(model.downloadBytes.megabytes))."
        case .downloading(let bytes, _) where model.isSystem: "iOS is downloading it… \(bytes) %"
        case .downloading(let bytes, _): "Downloading… \(bytes * 100 / max(model.downloadBytes, 1)) % of \(model.downloadBytes.megabytes)"
        case .verifying: "Verifying the download…"
        case .installing: "Unpacking…"
        case .failed(let reason, _): "Download failed: \(reason)"
        }
        if isSelected, state != .ready {
            return status + " Selected; \(SpeechModelCatalog.moonshineTiny.displayName) is used until it is downloaded."
        }
        return controller.isTranscribing && controller.activeSpeechModel == model ? status + " Transcribing now." : status
    }

    /// A model that needs most of the device's memory will be slow, or iOS ends the app.
    private var memoryWarning: String? {
        let memory = Int64(ProcessInfo.processInfo.physicalMemory)
        guard !model.isBundled, model.minRAMBytes * 2 > memory else { return nil }
        let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(1))
        return "Needs about \((Double(model.minRAMBytes) / 1e9).formatted(format)) GB of memory; this device has \((Double(memory) / 1_073_741_824).formatted(format)) GB."
    }
}

private struct LocalModelRow: View {
    let controller: TranscriptionController
    @State private var confirmsDelete = false

    private var manager: LocalModelManager { controller.localModels }
    private var size: String { manager.model.file.sizeBytes.megabytes }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(manager.engine == .unknown ? "On-device model" : manager.modelName).font(.body.weight(.medium))
            Text(status).font(.footnote).foregroundStyle(.secondary).monospacedDigit()
        }
        .confirmationDialog("Delete the model?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { controller.deleteLocalModel() }
        } message: {
            Text("\(manager.modelName) (\(size)) will be removed from this device. Local AI summaries will need it downloaded again.")
        }
        if manager.state.isBusy {
            Button("Cancel") { manager.cancel() }
        } else if manager.state.canDownload {
            Button("Download \(size)") { manager.download() }
        } else if manager.state == .ready, manager.engine == .liteRT {
            Button("Delete model", role: .destructive) { confirmsDelete = true }
        }
    }

    private var status: String {
        if manager.engine == .appleIntelligence { return "Provided and stored by iOS. Writes the Local AI summaries." }
        return switch manager.state {
        case .probing: "Checking this device…"
        case .ready: "Downloaded · \(size) in app storage. Writes the Local AI summaries."
        case .downloading(let bytes, _): "Downloading… \(bytes.megabytes) of \(size)"
        case .verifying, .installing: "Verifying the download…"
        case .failed(let reason, _): "Download failed: \(reason)"
        case .notDownloaded: "Not downloaded (\(size)). Needed for Local AI summaries."
        }
    }
}

private extension Bundle {
    var version: String { infoDictionary?["CFBundleShortVersionString"] as? String ?? "" }
}
