import Foundation

/// What is happening to one video right now, in the words the Inbox row and
/// the video page show: "Getting captions… 3s", "Writing brief with
/// ChatGPT… 12s", "Queued (2 ahead)".
public enum VideoStage: Equatable, Sendable {
    case waitingToSave(ahead: Int)
    case gettingCaptions(since: Date)
    case queuedForBrief(ahead: Int)
    case writingBrief(writer: String, since: Date)
    case checkingQuotes
    /// Ask: choosing the passages to send.
    case readingTranscript
    /// Ask: waiting for the writer's answer.
    case asking(writer: String, since: Date)
    /// Ask: the answer is streaming in; its quotes are checked when it ends.
    case answering(since: Date)
    case failed(String)

    public var startedAt: Date? {
        switch self {
        case .gettingCaptions(let since), .writingBrief(_, let since), .asking(_, let since), .answering(let since): return since
        default: return nil
        }
    }

    public var isFailure: Bool { if case .failed = self { return true } else { return false } }

    public func label(now: Date = Date()) -> String {
        switch self {
        case .waitingToSave(let ahead): return Self.queued(ahead)
        case .gettingCaptions(let since): return "Getting captions…" + Self.elapsed(since, now)
        case .queuedForBrief(let ahead): return Self.queued(ahead)
        case .writingBrief(let writer, let since): return "Writing brief with \(writer)…" + Self.elapsed(since, now)
        case .checkingQuotes: return "Checking quotes…"
        case .readingTranscript: return "Reading the transcript…"
        case .asking(let writer, let since): return "Asking \(writer)…" + Self.elapsed(since, now)
        case .answering(let since): return "Checking quotes when it finishes…" + Self.elapsed(since, now)
        case .failed(let message): return message
        }
    }

    private static func queued(_ ahead: Int) -> String { ahead > 0 ? "Queued (\(ahead) ahead)" : "Queued" }

    /// Whole seconds after the first one, so a fast step never shows "0s".
    private static func elapsed(_ since: Date, _ now: Date) -> String {
        let seconds = Int(now.timeIntervalSince(since))
        return seconds >= 1 ? " \(seconds)s" : ""
    }

    /// The first sentence of an error, for a one-line failure.
    public static func oneSentence(_ message: String) -> String {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "Something went wrong." }
        var first = text
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { sentence, _, _, stop in
            if let sentence { first = sentence.trimmingCharacters(in: .whitespacesAndNewlines) }
            stop = true
        }
        let line = first.split(whereSeparator: \.isNewline).first.map(String.init) ?? first
        let clipped = line.count > 140 ? String(line.prefix(139)) + "…" : line
        return clipped.last.map { ".!?…".contains($0) } == true ? clipped : clipped + "."
    }

    /// The sidebar footer: "Saving 2 · Briefing 3 · 4 queued", or nil when idle.
    public static func summary(saving: Int, briefing: Int, queued: Int) -> String? {
        var parts: [String] = []
        if saving > 0 { parts.append("Saving \(saving)") }
        if briefing > 0 { parts.append("Briefing \(briefing)") }
        if queued > 0 { parts.append("\(queued) queued") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
