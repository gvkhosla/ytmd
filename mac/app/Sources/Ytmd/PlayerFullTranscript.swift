import AppKit
import SwiftUI
import YtmdIntegration

/// Timestamped passages, with chapter headings folded in so scanning is cheap.
struct TranscriptView: View {
    @Environment(AppState.self) private var state
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let payload: TranscriptPayload

    private enum Row: Identifiable {
        case chapter(Chapter)
        case passage(Passage)

        var id: String {
            switch self {
            case .chapter(let chapter): return "chapter-\(chapter.start)"
            case .passage(let passage): return "passage-\(passage.passageIndex)"
            }
        }
    }

    /// Chapter headings go before the first passage that starts at or after
    /// the chapter, so a heading never sits above earlier speech.
    private var rows: [Row] {
        var rows: [Row] = []
        var chapters = payload.video.chapters.sorted { $0.start < $1.start }[...]
        for passage in payload.passages {
            while let next = chapters.first, next.start <= passage.start + 1 {
                rows.append(.chapter(next))
                chapters = chapters.dropFirst()
            }
            rows.append(.passage(passage))
        }
        return rows
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { row in
                        switch row {
                        case .chapter(let chapter):
                            ChapterHeading(chapter: chapter, videoID: payload.video.id)
                                .id(row.id)
                        case .passage(let passage):
                            PassageRow(passage: passage, videoID: payload.video.id, title: payload.video.title)
                                .id(passage.passageIndex)
                        }
                    }
                    Color.clear.frame(height: Theme.Metrics.section)
                }
                .padding(.horizontal, Theme.Metrics.wide)
                .padding(.top, Theme.Metrics.group)
                .frame(maxWidth: Theme.Metrics.readingWidth, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onAppear {
                if let value = state.highlightedPassage { proxy.scrollTo(value, anchor: .center) }
            }
            .onChange(of: state.highlightedPassage) { _, value in
                guard let value else { return }
                withAnimation(Theme.motion(reduceMotion)) {
                    proxy.scrollTo(value, anchor: .center)
                }
            }
        }
        .accessibilityLabel("Transcript with \(payload.passages.count) passages")
    }
}

struct ChapterHeading: View {
    let chapter: Chapter
    let videoID: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            PlayerTimestamp(seconds: chapter.start, videoID: videoID)
                .frame(width: Theme.Player.timeColumn, alignment: .leading)
            Text(chapter.title)
                .font(Theme.Fonts.headline)
                .foregroundStyle(Theme.ink)
            Rectangle()
                .fill(Theme.hairline)
                .frame(height: Theme.Metrics.hairline)
                .padding(.leading, Theme.Metrics.compact)
        }
        .padding(.top, Theme.Metrics.group)
        .padding(.bottom, 6)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Chapter \(chapter.title), starts at \(Format.spoken(chapter.start))")
    }
}

struct PassageRow: View {
    @Environment(AppState.self) private var state
    let passage: Passage
    let videoID: String
    let title: String

    @State private var isHovering = false

    private var isHighlighted: Bool { state.highlightedPassage == passage.passageIndex }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            PlayerTimestamp(seconds: passage.start, videoID: videoID)
                .frame(width: Theme.Player.timeColumn, alignment: .leading)
            Text(passage.text)
                .font(Theme.Fonts.body)
                .lineSpacing(4)
                .foregroundStyle(Theme.ink)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: Theme.Metrics.controlRadius)
                .fill(isHighlighted ? Theme.highlight : (isHovering ? Theme.well : Color.clear))
        )
        .padding(.horizontal, -8)
        .onHover { isHovering = $0 }
        .contextMenu {
            Button("Copy Passage") { state.copyPassage(passage) }
            Button("Copy as Quote with Link") { state.copyCitation(passage, title: title) }
            Button("Copy Local Evidence Link") { state.copyEvidenceLink(passage) }
            Button("Apply This Passage to Repo…") { state.prepareHandoff(scope: .timeRange(start: passage.start, end: passage.end), forRepo: true) }
            Button("Use This Passage with Agent…") { state.prepareHandoff(scope: .timeRange(start: passage.start, end: passage.end)) }
            Divider()
            Button("Play from \(Format.timestamp(passage.start))") { state.seek(to: passage.start) }
            if let url = URL(string: passage.url) {
                Button("Open on YouTube at \(Format.timestamp(passage.start))") { NSWorkspace.shared.open(url) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(Format.spoken(passage.start)): \(passage.text)")
    }
}
