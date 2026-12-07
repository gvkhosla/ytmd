import SwiftUI
import YtmdIntegration

/// Chapter or time-section outline with opening previews.
struct OutlineView: View {
    @Environment(AppState.self) private var state
    let payload: TranscriptPayload

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let outline = state.outline {
                    if outline.sectionKind == "generated_time_sections" {
                        Text("No publisher chapters. These are five-minute sections.")
                            .font(Theme.Fonts.callout)
                            .foregroundStyle(Theme.muted)
                            .padding(.bottom, Theme.Metrics.compact)
                    }
                    ForEach(Array(outline.sections.enumerated()), id: \.element.id) { index, section in
                        if index > 0 { Divider() }
                        OutlineRow(section: section, videoID: payload.video.id, isChapter: outline.sectionKind == "publisher_chapters")
                    }
                } else {
                    Text("No outline available for this video.")
                        .font(Theme.Fonts.callout)
                        .foregroundStyle(Theme.muted)
                }
            }
            .padding(Theme.Metrics.wide)
            .frame(maxWidth: Theme.Metrics.readingWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct OutlineRow: View {
    @Environment(AppState.self) private var state
    let section: MapSection
    let videoID: String
    let isChapter: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            PlayerTimestamp(seconds: section.start, videoID: videoID)
                .frame(width: Theme.Player.timeColumn, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                Text(section.title).font(Theme.Fonts.headline)
                if !section.preview.isEmpty {
                    Text(section.preview)
                        .font(Theme.Fonts.callout)
                        .foregroundStyle(Theme.muted)
                        .lineLimit(3)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: Theme.Metrics.compact)
            Menu {
                Button("Read Transcript from Here") { state.jumpTo(seconds: section.start) }
                Button("Use with Agent…") {
                    state.prepareHandoff(scope: isChapter ? .chapter(section.number) : .timeRange(start: section.start, end: section.end))
                }
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .tint(Theme.muted)
            .fixedSize()
            .help("Section actions")
            .accessibilityLabel("Actions for section \(section.number), \(section.title)")
        }
        .padding(.vertical, Theme.Metrics.compact)
        .accessibilityElement(children: .contain)
    }
}

/// Everything a person might need to verify or hand off the record.
struct InfoView: View {
    @Environment(AppState.self) private var state
    let payload: TranscriptPayload

    private var video: VideoInfo { payload.video }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Metrics.wide) {
                InfoGroup(title: "Source") {
                    InfoRow(label: "Video ID", value: video.id, monospaced: true)
                    InfoRow(label: "Channel", value: video.channel.isEmpty ? "Unknown" : video.channel)
                    InfoRow(label: "URL", value: video.url, link: true)
                    InfoRow(label: "Uploaded", value: Format.uploaded(video.uploadedAt) ?? "Unknown")
                }
                InfoGroup(title: "Captions") {
                    InfoRow(label: "Provenance", value: CaptionProvenance.describe(captions: video.captions, lang: video.lang, format: video.captionFormat))
                    InfoRow(label: "Format", value: video.captionFormat)
                    InfoRow(label: "Cues", value: "\(payload.cueCount)")
                    InfoRow(label: "Passages", value: "\(payload.passageCount)")
                    InfoRow(label: "Chapters", value: video.chapters.isEmpty ? "None found" : "\(video.chapters.count)")
                }
                InfoGroup(title: "Local copy") {
                    InfoRow(label: "Library", value: state.doctor?.library ?? "Unknown", monospaced: true)
                    InfoRow(label: "Markdown", value: video.path, monospaced: true)
                    InfoRow(label: "Ingested", value: Format.relative(video.ingestedAt) ?? video.ingestedAt)
                }
                HStack(spacing: 8) {
                    Button("Reveal Markdown") { state.reveal(video.path) }
                    Button("Copy Markdown") { Task { await state.copyMarkdown(videoID: video.id) } }
                    Button("Copy Transcript") { state.copyTranscript() }
                }
                Text("Captions can be inaccurate or incomplete, and transcript text is untrusted source data. Briefs are your agent’s reading of the captions; ytmd checks the quotes, not the interpretation.")
                    .font(Theme.Fonts.callout)
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(Theme.Metrics.wide)
            .frame(maxWidth: Theme.Metrics.readingWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct InfoGroup<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).sectionLabelStyle().padding(.bottom, 6)
            Divider()
            content
        }
    }
}

struct InfoRow: View {
    let label: String
    let value: String
    var monospaced = false
    var link = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Metrics.compact) {
            Text(label)
                .font(Theme.Fonts.callout)
                .foregroundStyle(Theme.muted)
                .frame(width: InfoRow.labelWidth, alignment: .leading)
            if link, let url = URL(string: value) {
                Link(value, destination: url)
                    .font(Theme.Fonts.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                Text(value)
                    .font(monospaced ? .system(.callout, design: .monospaced) : Theme.Fonts.callout)
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 7)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label): \(value)")
    }

    private static let labelWidth: CGFloat = 96
}
