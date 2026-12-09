import AppKit
import YtmdIntegration
import SwiftUI

/// Design tokens. The app follows macOS: system materials, system text
/// colours, and one green accent for timestamps, verification and the primary
/// action. Serif is reserved for reading (titles, briefs, transcripts).
enum Theme {
    static func adaptive(_ light: NSColor, _ dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        })
    }

    /// Reading surface: warm paper in light mode, soft graphite in dark.
    static let paper = adaptive(NSColor(srgbRed: 0.988, green: 0.984, blue: 0.972, alpha: 1), NSColor(srgbRed: 0.118, green: 0.118, blue: 0.122, alpha: 1))
    static let ink = Color.primary
    static let muted = Color.secondary
    static let faint = Color(nsColor: .tertiaryLabelColor)
    static let green = adaptive(NSColor(srgbRed: 0.016, green: 0.471, blue: 0.341, alpha: 1), NSColor(srgbRed: 0.290, green: 0.851, blue: 0.627, alpha: 1))
    static let selected = adaptive(NSColor(srgbRed: 0.820, green: 0.980, blue: 0.898, alpha: 1), NSColor(srgbRed: 0.024, green: 0.306, blue: 0.231, alpha: 1))
    static let onGreen = adaptive(NSColor.white, NSColor(srgbRed: 0.020, green: 0.180, blue: 0.086, alpha: 1))
    static let hairline = Color.primary.opacity(0.09)
    static let well = Color.primary.opacity(0.045)
    static let highlight = adaptive(NSColor(srgbRed: 0.996, green: 0.949, blue: 0.780, alpha: 1), NSColor(srgbRed: 0.259, green: 0.220, blue: 0.043, alpha: 1))

    enum Metrics {
        static let controlRadius: CGFloat = 6
        static let cardRadius: CGFloat = 10
        static let citationRadius: CGFloat = 4
        static let hairline: CGFloat = 1
        static let compact: CGFloat = 12
        static let group: CGFloat = 20
        static let wide: CGFloat = 32
        static let section: CGFloat = 48
        /// Comfortable measure for reading text.
        static let readingWidth: CGFloat = 640
        static let gridMin: CGFloat = 232
    }

    /// The type scale from DESIGN.md. Inter everywhere; use these, not ad-hoc sizes.
    enum Fonts {
        static let display = Font.inter(28, .semibold, relativeTo: .largeTitle)
        static let title = Font.inter(22, .semibold, relativeTo: .title)
        static let lede = Font.inter(17, .regular, relativeTo: .title3)
        static let headline = Font.inter(15, .semibold, relativeTo: .headline)
        static let body = Font.inter(14, .regular, relativeTo: .body)
        static let callout = Font.inter(13, .regular, relativeTo: .callout)
        static let caption = Font.inter(11.5, .medium, relativeTo: .caption)
        static let time = Font.inter(12.5, .medium, relativeTo: .callout).monospacedDigit()
        // Older names kept so existing views compile while lanes migrate.
        static let pageTitle = display
        static let videoTitle = title
        static let reading = body
        static let sectionLabel = caption
    }

    /// One spring for everything that moves. Critically damped: no bounce.
    static func motion(_ reduce: Bool) -> Animation? {
        reduce ? nil : .spring(response: 0.3, dampingFraction: 1)
    }

    static func timestampFont() -> Font { Fonts.time }

    static func durationFont() -> Font { Font.inter(11.5, .medium, relativeTo: .caption).monospacedDigit() }
}

extension View {
    /// A one-pixel separator that reads correctly in both appearances.
    func hairlineBorder(radius: CGFloat = Theme.Metrics.controlRadius, color: Color = Theme.hairline) -> some View {
        overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(color, lineWidth: Theme.Metrics.hairline)
        )
    }

    /// Small uppercase label above a group, like Finder and Notes.
    func sectionLabelStyle() -> some View {
        font(Theme.Fonts.sectionLabel).tracking(0.6).textCase(.uppercase).foregroundStyle(Theme.muted)
    }
}

/// Timestamps are the product's citation primitive: monospace, green, and
/// always a real link to the second in the video.
struct TimestampButton: View {
    let seconds: Double
    let url: String
    var compact: Bool = false

    @Environment(\.openURL) private var openURL
    @State private var hovering = false

    private var label: String { Format.timestamp(seconds) }

    var body: some View {
        Button {
            if let target = URL(string: url) { openURL(target) }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "play.fill").font(.system(size: compact ? 7 : 8)).opacity(hovering ? 1 : 0.7)
                Text(label)
                    .font(compact ? Theme.durationFont() : Theme.timestampFont())
                    .monospacedDigit()
            }
            .foregroundStyle(Theme.green)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Theme.green.opacity(hovering ? 0.16 : 0.09), in: RoundedRectangle(cornerRadius: Theme.Metrics.citationRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Play from \(label) on YouTube")
        .accessibilityLabel("Play from \(Format.spoken(seconds))")
        .accessibilityHint("Opens YouTube at this timestamp")
    }
}

/// A YouTube thumbnail that loads lazily and keeps a calm placeholder.
struct Thumbnail: View {
    let id: String
    var duration: Double?
    var radius: CGFloat = Theme.Metrics.controlRadius

    var body: some View {
        Color.clear
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                AsyncImage(url: InboxVideo.thumbnail(id), transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        ZStack {
                            Theme.well
                            Image(systemName: "play.rectangle").font(.title2).foregroundStyle(Theme.faint)
                        }
                    }
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let duration, duration > 0 {
                    Text(Format.timestamp(duration))
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .padding(6)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(.primary.opacity(0.06)))
            .accessibilityHidden(true)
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

    /// "1 hr 15 min" / "19 min" for headers, where seconds are noise.
    static func length(_ seconds: Double) -> String {
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "\(max(minutes, 1)) min" }
        let rest = minutes % 60
        return rest == 0 ? "\(minutes / 60) hr" : "\(minutes / 60) hr \(rest) min"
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

    static func ago(_ date: Date, now: Date = Date()) -> String {
        let hours = now.timeIntervalSince(date) / 3600
        if hours < 1 { return "just now" }
        if hours < 24 { return "\(Int(hours)) hr ago" }
        let days = Int(hours / 24)
        if days == 1 { return "yesterday" }
        if days < 7 { return "\(days) days ago" }
        return date.formatted(.dateTime.month(.abbreviated).day())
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
        let date = formatter.date(from: iso) ?? {
            formatter.formatOptions = [.withInternetDateTime]
            return formatter.date(from: iso)
        }()
        guard let date else { return nil }
        return RelativeDateTimeFormatter().localizedString(for: date, relativeTo: Date())
    }
}

/// The verdict word that leads every digest row and brief (DESIGN.md → Verdicts).
/// Text weight carries the meaning; only the skim start time is green.
struct VerdictLabel: View {
    let verdict: Brief.Verdict?
    var startAt: Double?

    var body: some View {
        Group {
            switch verdict {
            case .watch?:
                Text("Watch").foregroundStyle(Theme.ink).fontWeight(.semibold)
            case .skim?:
                HStack(spacing: 4) {
                    Text("Skim").foregroundStyle(Theme.ink).fontWeight(.semibold)
                    if let startAt { Text(Format.timestamp(startAt)).foregroundStyle(Theme.green).monospacedDigit() }
                }
            case .skip?:
                Text("Skip").foregroundStyle(Theme.faint).fontWeight(.medium)
            case nil:
                EmptyView()
            }
        }
        .font(Theme.Fonts.caption)
        .textCase(.uppercase)
        .tracking(0.6)
        .accessibilityElement(children: .combine)
    }
}

/// What is happening to a video, in caption weight: "Getting captions… 4s",
/// "Writing brief with ChatGPT… 12s", "Queued (2 ahead)". Ticks once a
/// second only while a timed step runs. No spinner: the sidebar footer
/// carries the app's one.
struct StageLabel: View {
    let stage: VideoStage

    var body: some View {
        Group {
            if let since = stage.startedAt {
                TimelineView(.periodic(from: since, by: 1)) { context in
                    Text(stage.label(now: context.date))
                }
            } else {
                Text(stage.label())
            }
        }
        .font(Theme.Fonts.caption)
        .foregroundStyle(stage.isFailure ? Theme.ink : Theme.muted)
        .monospacedDigit()
        .lineLimit(1)
    }
}
