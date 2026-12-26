import AviFoneCore
import LocalAI
import SwiftUI

struct SummarySection: View {
    let controller: TranscriptionController
    @State private var isExpanded = true

    var body: some View {
        Section(isExpanded: $isExpanded) {
            if controller.localModels.state == .ready {
                summary
            } else {
                LocalModelSetup(manager: controller.localModels)
            }
        } header: {
            Button { withAnimation { isExpanded.toggle() } } label: {
                HStack {
                    Text("Last 15 minutes")
                    Spacer()
                    if controller.isSummarizing { ProgressView().controlSize(.mini) }
                    if let summary = controller.summary {
                        Text("Updated \(summary.updatedAt, format: .dateTime.hour().minute())").font(.caption)
                    }
                    Image(systemName: "chevron.down")
                        .font(.caption)
                        .rotationEffect(.degrees(isExpanded ? 0 : -90))
                }
            }
            .buttonStyle(.plain)
            .accessibilityHint(isExpanded ? "Hides the summary" : "Shows the summary")
        }
    }

    @ViewBuilder private var summary: some View {
        if let summary = controller.summary {
            VStack(alignment: .leading, spacing: 8) {
                if !summary.topic.isEmpty { Text(summary.topic).font(.headline) }
                list(summary.points, symbol: "circle.fill", scale: 0.35)
                if !summary.actionItems.isEmpty {
                    Text("Action items & questions").font(.subheadline.bold()).padding(.top, 4)
                    list(summary.actionItems, symbol: "square", scale: 0.9)
                }
                if let author = controller.summaryAuthor {
                    Text("Written by \(author)").font(.caption).foregroundStyle(.secondary)
                }
            }
            .textSelection(.enabled)
        } else {
            Text("A summary of the conversation appears here about a minute after transcription starts. The first one takes longer while the model loads.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private func list(_ items: [String], symbol: String, scale: Double) -> some View {
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: symbol)
                    .font(.system(size: 14 * scale))
                    .frame(width: 14)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(item).font(.subheadline)
            }
        }
    }
}

/// Shown until this device has a model that can write summaries.
private struct LocalModelSetup: View {
    let manager: LocalModelManager

    var body: some View {
        switch manager.state {
        case .probing: ProgressLine(text: "Checking this device…")
        case .notDownloaded(let have, let total):
            Text("Local AI runs on this device with \(manager.modelName) (\(total?.megabytes ?? "a one-time") download, once). Keep AviFone open while it downloads; nothing is sent anywhere.")
                .font(.subheadline)
            Button(have > 0 ? "Resume (\(have.megabytes) of \(total?.megabytes ?? "?"))" : "Download \(total?.megabytes ?? "")") {
                manager.download()
            }
        case .downloading(let bytes, let total):
            VStack(alignment: .leading) {
                ProgressView(value: Double(bytes), total: Double(max(total ?? 0, bytes, 1)))
                Text("\(bytes.megabytes) of \(total?.megabytes ?? "?")").font(.footnote).monospacedDigit()
            }
            Button("Cancel", role: .cancel) { manager.cancel() }
        case .verifying: ProgressLine(text: "Verifying the download…")
        case .installing: ProgressLine(text: "Unpacking…")
        case .failed(let reason, _):
            ErrorText("Download failed: \(reason)")
            Button("Retry") { manager.download() }
        case .ready: EmptyView()
        }
    }
}
