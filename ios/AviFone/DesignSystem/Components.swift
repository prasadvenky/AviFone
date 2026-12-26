import AviFoneCore
import SwiftUI

/// The one large button of a screen; red while the feature is running.
struct PrimaryActionButton: View {
    let title: String
    let systemImage: String
    var isRunning = false
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            // Not a Label: a form tints its icon, which makes it vanish into the button.
            HStack {
                Image(systemName: isRunning ? "stop.fill" : systemImage).accessibilityHidden(true)
                Text(title)
            }
            .font(.headline)
            // The accent color is light in dark mode.
            .foregroundStyle(colorScheme == .dark && !isRunning ? .black : .white)
            .frame(maxWidth: .infinity, minHeight: 40)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .tint(isRunning ? .red : .accentColor)
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
    }
}

/// A spinner with a few words.
struct ProgressLine: View {
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text).font(.footnote)
        }
        .accessibilityElement(children: .combine)
    }
}

/// An input level on a -60...0 dBFS scale, so that a live microphone visibly moves.
struct LevelMeter: View {
    let title: String
    let decibels: Float

    var body: some View {
        let fraction = Double(min(max((decibels + 60) / 60, 0), 1))
        HStack(spacing: 8) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            ProgressView(value: fraction).animation(.linear(duration: 0.2), value: fraction)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(fraction.formatted(.percent.precision(.fractionLength(0))))
    }
}

struct ErrorText: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle")
            .font(.footnote)
            .foregroundStyle(.red)
    }
}

/// Speaker colors: Okabe-Ito colorblind-safe hues, adjusted for contrast in light and dark.
extension Color {
    static func speaker(_ index: Int) -> Color {
        let palette: [(light: UInt32, dark: UInt32)] = [
            (0x0072B2, 0x56B4E9), (0xB35F00, 0xE69F00), (0x007A5A, 0x2EC4A0), (0xB0558F, 0xE38FC6),
        ]
        let pair = palette[index % palette.count]
        return Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(rgb: pair.dark) : UIColor(rgb: pair.light) })
    }
}

private extension UIColor {
    convenience init(rgb: UInt32) {
        self.init(
            red: CGFloat(rgb >> 16 & 0xFF) / 255, green: CGFloat(rgb >> 8 & 0xFF) / 255,
            blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
}

extension Int64 {
    /// "345 MB"
    var megabytes: String { "\((Double(self) / 1_000_000).formatted(.number.precision(.fractionLength(0)))) MB" }
}
