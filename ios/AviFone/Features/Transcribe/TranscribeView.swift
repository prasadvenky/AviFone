import AviFoneCore
import LocalAI
import SwiftUI

struct TranscribeView: View {
    @Bindable var controller: TranscriptionController
    @State private var asksForConsent = false
    @State private var editedSpeaker: Speaker?
    @State private var visibleLines: Set<TranscriptLine.ID> = []

    var body: some View {
        ScrollViewReader { scroll in
            List {
                Section {
                    PrimaryActionButton(
                        title: controller.isTranscribing ? "Stop transcribing" : "Start transcribing",
                        systemImage: "text.bubble", isRunning: controller.isTranscribing, action: toggle)
                } footer: {
                    VStack(alignment: .leading, spacing: 8) {
                        if let message = controller.message { ErrorText(message) }
                        TranscriptionStatus(controller: controller)
                    }
                }
                SummarySection(controller: controller)
                transcript
            }
            // Follow new lines as they arrive, unless the user scrolled away from the end.
            .onChange(of: controller.lines.last?.id) { previous, last in
                guard let last, previous.map(visibleLines.contains) ?? true else { return }
                withAnimation { scroll.scrollTo(last, anchor: .bottom) }
            }
        }
        .navigationTitle("Transcribe")
        .alert("Before you start", isPresented: $asksForConsent) {
            Button("I understand") {
                controller.giveConsent()
                Task { await controller.start() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("""
                Speech is transcribed on this device, and the summary of the last 15 minutes is written on it too. \
                Audio and text never leave it; the network is only used to download models.

                Make sure everyone being recorded agrees, and don't use the summary for confidential, customer or \
                patient conversations. The transcript is kept only in memory, for the last 15 minutes.
                """)
        }
        .sheet(item: $editedSpeaker) { speaker in
            SpeakerEditor(speaker: speaker, others: people.filter { $0 != speaker }, controller: controller)
        }
    }

    private func toggle() {
        if controller.isTranscribing {
            controller.stop()
        } else if controller.hasConsent {
            Task { await controller.start() }
        } else {
            asksForConsent = true
        }
    }

    /// Merged labels share one speaker.
    private var people: [Speaker] {
        Set(controller.speakers.values).sorted { $0.label < $1.label }
    }

    private var transcript: some View {
        Section {
            if !people.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(people) { speaker in
                            Button { editedSpeaker = speaker } label: { SpeakerName(speaker: speaker) }
                                .buttonStyle(.bordered)
                                .buttonBorderShape(.capsule)
                                .tint(.primary)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Clean up transcript", isOn: $controller.isCleanupEnabled)
                Text(cleanupNote).font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(controller.lines) { line in
                if let speaker = controller.speakers[line.speaker] {
                    TranscriptRow(line: line, speaker: speaker, showsCleaned: controller.isCleanupEnabled) {
                        editedSpeaker = speaker
                    }
                    .id(line.id)
                    .onAppear { visibleLines.insert(line.id) }
                    .onDisappear { visibleLines.remove(line.id) }
                }
            }
        } header: {
            HStack {
                Text("Transcript")
                Spacer()
                if !controller.lines.isEmpty {
                    Button("Clear", action: controller.clearTranscript).font(.footnote).textCase(nil)
                }
            }
        } footer: {
            if controller.lines.isEmpty {
                Text("Each line appears about a second after someone finishes speaking. Up to 4 speakers get their own color.")
            }
        }
    }

    private var cleanupNote: String {
        controller.isCleanupEnabled && controller.localModels.state != .ready
            ? "Starts once the Local AI model above is ready."
            : "Fixes punctuation and drops “um”s on this device. Tap a cleaned line to see the original."
    }
}

/// What the running session is doing.
private struct TranscriptionStatus: View {
    let controller: TranscriptionController

    var body: some View {
        if controller.isLoadingModels { ProgressLine(text: "Loading speech models…") }
        if controller.isTranscribing {
            Label(
                controller.isSpeechActive ? "Someone is speaking…" : "Listening",
                systemImage: controller.isSpeechActive ? "waveform" : "mic.fill"
            )
            .foregroundStyle(.red)
            if let model = modelText { Text(model) }
            LevelMeter(title: "Mic", decibels: controller.microphoneLevel > 0 ? 20 * log10(controller.microphoneLevel) : -100)
            if controller.hasDroppedAudio {
                ErrorText("Some audio was dropped: this device couldn't keep up with the speech model.")
            }
            if controller.isMicrophoneSilent {
                ErrorText("No sound is reaching the microphone. Check that another app isn't using it.")
            }
        }
    }

    private var modelText: String? {
        guard let active = controller.activeSpeechModel else { return nil }
        if active != controller.speechModel {
            return "\(active.displayName) · \(controller.speechModel.displayName) isn't ready; see Settings"
        }
        if let standIn = controller.standInModel {
            return "\(active.displayName) · unavailable right now, using \(standIn.displayName)"
        }
        return active.displayName
    }
}
