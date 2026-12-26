import AviFoneCore
import SwiftUI

struct TranscriptRow: View {
    let line: TranscriptLine
    let speaker: Speaker
    let showsCleaned: Bool
    let onEditSpeaker: () -> Void
    @State private var showsOriginal = false

    private var cleaned: String? { showsCleaned ? line.cleaned : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Button(action: onEditSpeaker) {
                    Text(speaker.name).font(.subheadline.bold()).foregroundStyle(Color.speaker(speaker.colorIndex))
                        .contentShape(.rect.inset(by: -10))
                }
                .buttonStyle(.borderless)
                .accessibilityHint("Renames this speaker")
                Text(line.start, format: .dateTime.hour().minute())
                if cleaned != nil { Text(showsOriginal ? "· original" : "· cleaned") }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            text
        }
        // Not selectable text: that takes the taps meant for the name.
        .contextMenu {
            Button("Copy", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = showsOriginal ? line.text : cleaned ?? line.text
            }
        }
        .listRowBackground(
            Color.speaker(speaker.colorIndex).opacity(0.12)
                .overlay(alignment: .leading) { Color.speaker(speaker.colorIndex).frame(width: 4) }
                .background(Color(.secondarySystemGroupedBackground)))
    }

    @ViewBuilder private var text: some View {
        if let cleaned {
            Button { showsOriginal.toggle() } label: {
                Text(showsOriginal ? line.text : cleaned).frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .accessibilityHint(showsOriginal ? "Shows the cleaned line" : "Shows the original line")
        } else {
            Text(line.text)
        }
    }
}

struct SpeakerName: View {
    let speaker: Speaker

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(Color.speaker(speaker.colorIndex)).frame(width: 10, height: 10)
            Text(speaker.name)
        }
    }
}

/// Names a speaker, or says that two of them are the same person.
struct SpeakerEditor: View {
    let speaker: Speaker
    let others: [Speaker]
    let controller: TranscriptionController
    @State private var name: String
    @Environment(\.dismiss) private var dismiss

    init(speaker: Speaker, others: [Speaker], controller: TranscriptionController) {
        self.speaker = speaker
        self.others = others
        self.controller = controller
        _name = State(initialValue: speaker.name)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField("Name", text: $name)
                        .textContentType(.name)
                        .submitLabel(.done)
                        .onSubmit(save)
                }
                if !others.isEmpty {
                    Section("Same person as…") {
                        ForEach(others) { other in
                            Button {
                                controller.mergeSpeaker(speaker.label, into: other.label)
                                dismiss()
                            } label: {
                                SpeakerName(speaker: other)
                            }
                            .tint(.primary)
                        }
                    }
                }
            }
            .navigationTitle("Speaker")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save) }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func save() {
        controller.renameSpeaker(speaker.label, to: name)
        dismiss()
    }
}
