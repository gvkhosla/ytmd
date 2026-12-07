import Foundation
import SwiftUI
import YtmdIntegration

extension Theme {
    /// Digest rows (DESIGN.md → Layout): small muted thumbnail, words first.
    enum Digest {
        static let thumbnailWidth: CGFloat = 96
        static let thumbnailHeight: CGFloat = 54
        static let thumbnailRestingOpacity = 0.85
        static let skipOpacity = 0.6
        static let rowVerticalPadding: CGFloat = 12
        static let rowHorizontalPadding: CGFloat = 10
        static let columnSpacing: CGFloat = 14
        static let lineSpacing: CGFloat = 3
        static let verdictSpacing: CGFloat = 8
        static let selectionOpacity = 0.14
        static let bodyLineSpacing: CGFloat = 4
        static let searchTitleLimit = 8
        /// Matches the `limit` AppState sends with every passage search.
        static let searchHitLimit = 40
        static let sheetWidth: CGFloat = 460
        static let sheetButtonWidth: CGFloat = 46
        static let emptyMeasure: CGFloat = 400
        static let emptyPadding: CGFloat = 72
        /// `display` tracking from the type scale.
        static let displayTracking: CGFloat = -0.4
        /// Text measure plus the thumbnail column.
        static let columnWidth: CGFloat = Metrics.readingWidth + thumbnailWidth + columnSpacing + 2 * rowHorizontalPadding
        /// Hairlines start where the text starts.
        static let hairlineInset: CGFloat = rowHorizontalPadding + thumbnailWidth + columnSpacing
    }
}

/// One digest row, whether the video is saved or only in a channel feed.
struct DigestItem: Identifiable, Equatable {
    let id: String
    let title: String
    let channel: String
    let duration: Double?
    /// Published for feed videos, saved for library videos; drives the day sections.
    let date: Date?
    let feedVideo: InboxVideo?

    init(feed video: InboxVideo, saved: VideoSummary?) {
        id = video.id
        title = video.title
        channel = video.channel
        duration = saved?.durationS
        date = video.published
        feedVideo = video
    }

    init(saved video: VideoSummary) {
        id = video.id
        title = video.title
        channel = video.channel
        duration = video.durationS
        date = Digest.savedDate(video.ingestedAt)
        feedVideo = nil
    }
}

enum DigestDay: Int, CaseIterable {
    case today, yesterday, thisWeek, earlier

    var label: String {
        switch self {
        case .today: return "Today"
        case .yesterday: return "Yesterday"
        case .thisWeek: return "This week"
        case .earlier: return "Earlier"
        }
    }

    static func of(_ date: Date?, now: Date, calendar: Calendar) -> DigestDay {
        guard let date else { return .earlier }
        if calendar.isDate(date, inSameDayAs: now) { return .today }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return .yesterday }
        if let weekAgo = calendar.date(byAdding: .day, value: -7, to: calendar.startOfDay(for: now)), date >= weekAgo { return .thisWeek }
        return .earlier
    }
}

struct DigestSection: Identifiable {
    /// Nil for an unlabelled list, such as search results.
    let day: DigestDay?
    let items: [DigestItem]
    var id: Int { day?.rawValue ?? -1 }
}

/// Pure helpers behind the digest: grouping, the gist line, and time totals.
enum Digest {
    /// Groups already-sorted items by day, keeping their order within each day.
    static func sections(_ items: [DigestItem], now: Date = Date(), calendar: Calendar = .current) -> [DigestSection] {
        let grouped = Dictionary(grouping: items) { DigestDay.of($0.date, now: now, calendar: calendar) }
        return DigestDay.allCases.compactMap { day in
            grouped[day].map { DigestSection(day: day, items: $0) }
        }
    }

    /// The brief's gist, or the first sentence of its summary for older briefs.
    static func gist(_ brief: Brief?) -> String? {
        guard let brief else { return nil }
        if let gist = brief.gist?.trimmingCharacters(in: .whitespacesAndNewlines), !gist.isEmpty { return gist }
        let summary = brief.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        var first: String?
        summary.enumerateSubstrings(in: summary.startIndex..., options: .bySentences) { sentence, _, _, stop in
            first = sentence?.trimmingCharacters(in: .whitespacesAndNewlines)
            stop = true
        }
        return first.flatMap { $0.isEmpty ? nil : $0 }
    }

    static func isWorthYourTime(_ brief: Brief?) -> Bool {
        brief?.verdict == .watch || brief?.verdict == .skim
    }

    /// Minutes the brief says are worth watching, when it says.
    static func worthMinutes(_ brief: Brief?) -> Int? {
        guard isWorthYourTime(brief), let minutes = brief?.minutes, minutes > 0 else { return nil }
        return minutes
    }

    /// "3 worth your time · 41 min", or nil when nothing is.
    static func worthSummary(_ ids: [String], brief: (String) -> Brief?) -> String? {
        let worth = ids.map(brief).filter(isWorthYourTime)
        guard !worth.isEmpty else { return nil }
        let minutes = worth.compactMap(worthMinutes).reduce(0, +)
        return "\(worth.count) worth your time" + (minutes > 0 ? " · \(Format.length(Double(minutes * 60)))" : "")
    }

    private static let isoFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let iso = ISO8601DateFormatter()

    /// The engine's `ingested_at`, e.g. 2026-09-07T19:50:49.519111+00:00.
    static func savedDate(_ value: String) -> Date? {
        if let date = isoFractional.date(from: value) ?? iso.date(from: value) { return date }
        // Microsecond precision: drop the fraction and parse the rest.
        guard let dot = value.firstIndex(of: "."),
              let zone = value[dot...].firstIndex(where: { $0 == "+" || $0 == "-" || $0 == "Z" }) else { return nil }
        return iso.date(from: String(value[..<dot]) + String(value[zone...]))
    }
}
