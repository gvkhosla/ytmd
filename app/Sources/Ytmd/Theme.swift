import AppKit
import SwiftUI

/// Design tokens shared with the ytmd site and CLI documentation: near-white
/// paper, true black ink, one emerald action colour, hairline borders, and
/// monospace only for timestamps and durations.
enum Theme {
    static func adaptive(_ light: NSColor, _ dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        })
    }

    static let paper = adaptive(NSColor(srgbRed: 0.980, green: 0.980, blue: 0.980, alpha: 1), NSColor(srgbRed: 0.039, green: 0.039, blue: 0.039, alpha: 1))
    static let ink = adaptive(NSColor(srgbRed: 0.067, green: 0.067, blue: 0.067, alpha: 1), NSColor(srgbRed: 0.980, green: 0.980, blue: 0.980, alpha: 1))
    static let muted = adaptive(NSColor(srgbRed: 0.247, green: 0.247, blue: 0.275, alpha: 1), NSColor(srgbRed: 0.631, green: 0.631, blue: 0.667, alpha: 1))
    static let green = adaptive(NSColor(srgbRed: 0.016, green: 0.471, blue: 0.341, alpha: 1), NSColor(srgbRed: 0.204, green: 0.827, blue: 0.600, alpha: 1))
    static let greenHover = adaptive(NSColor(srgbRed: 0.024, green: 0.373, blue: 0.275, alpha: 1), NSColor(srgbRed: 0.431, green: 0.906, blue: 0.718, alpha: 1))
    static let selected = adaptive(NSColor(srgbRed: 0.820, green: 0.980, blue: 0.898, alpha: 1), NSColor(srgbRed: 0.024, green: 0.306, blue: 0.231, alpha: 1))
    static let onGreen = adaptive(NSColor.white, NSColor(srgbRed: 0.020, green: 0.180, blue: 0.086, alpha: 1))
    static let hairline = adaptive(NSColor(white: 0.067, alpha: 0.10), NSColor(white: 0.980, alpha: 0.12))
    static let highlight = adaptive(NSColor(srgbRed: 0.996, green: 0.949, blue: 0.780, alpha: 1), NSColor(srgbRed: 0.259, green: 0.220, blue: 0.043, alpha: 1))

    enum Metrics {
        static let controlRadius: CGFloat = 4
        static let citationRadius: CGFloat = 3
        static let hairline: CGFloat = 1
        static let compact: CGFloat = 12
        static let group: CGFloat = 20
        static let wide: CGFloat = 28
        static let section: CGFloat = 48
    }

    static func timestampFont() -> Font {
        .system(.callout, design: .monospaced).weight(.medium)
    }

    static func durationFont() -> Font {
        .system(.caption, design: .monospaced)
    }
}

extension View {
    /// A one-pixel separator that reads correctly in both appearances.
    func hairlineBorder(radius: CGFloat = Theme.Metrics.controlRadius, color: Color = Theme.hairline) -> some View {
        overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(color, lineWidth: Theme.Metrics.hairline)
        )
    }
}

/// Timestamps are the product's citation primitive: monospace, emerald, and
/// always a real link to the second in the video.
struct TimestampButton: View {
    let seconds: Double
    let url: String
    var compact: Bool = false

    @Environment(\.openURL) private var openURL

    private var label: String { Format.timestamp(seconds) }

    var body: some View {
        Button {
            if let target = URL(string: url) { openURL(target) }
        } label: {
            Text(label)
                .font(compact ? Theme.durationFont() : Theme.timestampFont())
                .foregroundStyle(Theme.green)
                .monospacedDigit()
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Theme.selected.opacity(0.55), in: RoundedRectangle(cornerRadius: Theme.Metrics.citationRadius))
        }
        .buttonStyle(.plain)
        .help("Play from \(label) on YouTube")
        .accessibilityLabel("Play from \(Format.spoken(seconds))")
        .accessibilityHint("Opens YouTube at this timestamp")
    }
}

enum Format {
    /// Matches the CLI's `timestamp()`: M:SS, or H:MM:SS past an hour.
    static func timestamp(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let total = Int(seconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d:%02d", minutes, secs)
    }

    /// Spoken form for VoiceOver, because "1:15" is read as a ratio.
    static func spoken(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        var parts: [String] = []
        if hours > 0 { parts.append("\(hours) hour\(hours == 1 ? "" : "s")") }
        if minutes > 0 { parts.append("\(minutes) minute\(minutes == 1 ? "" : "s")") }
        if secs > 0 || parts.isEmpty { parts.append("\(secs) second\(secs == 1 ? "" : "s")") }
        return parts.joined(separator: " ")
    }

    static func uploaded(_ value: String) -> String? {
        guard value.count >= 10 else { return value.isEmpty ? nil : value }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        guard let date = formatter.date(from: String(value.prefix(10))) else { return value }
        formatter.dateStyle = .medium
        formatter.dateFormat = nil
        return formatter.string(from: date)
    }

    static func relative(_ iso: String) -> String? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var date = formatter.date(from: iso)
        if date == nil {
            formatter.formatOptions = [.withInternetDateTime]
            date = formatter.date(from: iso)
        }
        guard let date else { return nil }
        let relative = RelativeDateTimeFormatter()
        relative.unitsStyle = .full
        return relative.localizedString(for: date, relativeTo: Date())
    }
}
