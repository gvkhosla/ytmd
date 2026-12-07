import Foundation

// Response models for the Rust engine's JSON contract. Field names mirror the
// Python CLI's `--json` output, so anything an agent reads is what the app shows.

struct EngineEnvelope<Payload: Decodable>: Decodable {
    let ok: Bool
    let data: Payload?
    let error: EngineErrorBody?
}

struct EngineErrorBody: Decodable, Error, LocalizedError {
    let code: String
    let message: String
    let next: [NextStep]?

    var errorDescription: String? { message }

    /// The CLI command a person can run instead, when the engine offers one.
    var suggestedCommand: String? { next?.first?.command }
    var suggestedAdvice: String? { next?.first?.ask }
}

struct NextStep: Decodable {
    let action: String
    let command: String
    let ask: String
}

struct VideoSummary: Decodable, Identifiable, Hashable {
    let id: String
    let title: String
    let channel: String
    let url: String
    let lang: String?
    let captions: String
    let durationS: Double?
    let uploadedAt: String
    let ingestedAt: String
    let captionFormat: String
    let passageCount: Int
    let hasChapters: Bool
    let path: String
}

struct Chapter: Decodable, Identifiable, Hashable {
    let number: Int?
    let start: Double
    let title: String
    let end: Double?
    let url: String

    var id: Double { start }
}

struct VideoInfo: Decodable, Hashable {
    let id: String
    let title: String
    let url: String
    let channel: String
    let uploadedAt: String
    let durationS: Double?
    let captions: String
    let lang: String?
    let captionFormat: String
    let ingestedAt: String
    let path: String
    let chapters: [Chapter]
    let passageCount: Int
}

struct Passage: Decodable, Identifiable, Hashable {
    let start: Double
    let end: Double
    let text: String
    let url: String
    let chapters: [Int]
    let passageIndex: Int

    var id: Int { passageIndex }
}

struct TranscriptPayload: Decodable {
    let video: VideoInfo
    let passages: [Passage]
    let cueCount: Int
    let passageCount: Int
}

struct ContextSpan: Decodable, Hashable {
    let start: Double
    let end: Double
    let text: String
    let url: String
}

struct MatchEntry: Decodable, Hashable {
    let start: Double
    let end: Double
    let text: String
    let url: String
    let score: Double
}

struct SearchHit: Decodable, Identifiable, Hashable {
    let videoId: String
    let title: String
    let captions: String
    let lang: String?
    let captionFormat: String?
    let start: Double
    let end: Double
    let text: String
    let url: String
    let score: Double
    let context: ContextSpan?
    let matches: [MatchEntry]?

    var id: String { "\(videoId)-\(start)" }
    var displayText: String { context?.text ?? text }
    var matchCount: Int { matches?.count ?? 1 }
}

struct SearchPayload: Decodable {
    let hits: [SearchHit]
    let query: String
}

struct ListPayload: Decodable {
    let videos: [VideoSummary]
    let library: String
}

struct MapSection: Decodable, Identifiable, Hashable {
    let number: Int
    let title: String
    let start: Double
    let end: Double?
    let captionChars: Int
    let preview: String
    let previewTruncated: Bool
    let empty: Bool

    var id: Int { number }
}

struct MapPayload: Decodable {
    let videoId: String
    let sectionKind: String
    let sections: [MapSection]
    let totalSections: Int
    let offset: Int
    let limit: Int
    let hasMore: Bool
}

struct DoctorPayload: Decodable {
    let ok: Bool
    let engineVersion: String
    let library: String
    let database: String
    let schema: Int
    let videos: Int
    let passages: Int
    let markdownFiles: Int
    let ytDlpPath: String?
    let ytDlpVersion: String?
    let ytDlpError: String?
    let notes: [String]
}

struct SavedVideo: Decodable {
    let status: String
    let id: String
    let title: String
    let channel: String
    let url: String
    let path: String
    let captions: String
    let lang: String?
    let durationS: Double?
    let captionFormat: String
    let chapters: [Chapter]
}

struct BatchResult: Decodable {
    let results: [BatchItem]
    let failed: Bool
}

struct BatchItem: Decodable, Identifiable {
    let status: String
    let url: String
    let video: SavedVideo?
    let error: EngineErrorBody?

    var id: String { url }
}

struct ExpandEntry: Decodable, Identifiable, Hashable {
    let id: String
    let title: String?
    let url: String
}

struct ExpandPayload: Decodable {
    let kind: String
    let entries: [ExpandEntry]
}

struct MarkdownPayload: Decodable {
    let markdown: String
    let path: String
}

struct ExportPayload: Decodable {
    let files: [String]
    let count: Int
    let directory: String
}

struct RemovePayload: Decodable {
    let status: String
    let id: String
}
