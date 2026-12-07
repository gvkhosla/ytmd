import SwiftUI
import YtmdIntegration

/// One video: a header with the thumbnail and the actions that matter, then
/// the Brief, Transcript, Outline, or Details below it.
struct VideoDetailView: View {
    @Environment(AppState.self) private var state
    let id: String

    var body: some View {
        Group {
            if let payload = state.transcript, payload.video.id == id {
                content(payload)
            } else if !state.isSaved(id), let video = state.inboxVideo(id) {
                UnsavedVideoView(video: video)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: id) { await state.select(id) }
        .navigationTitle(state.transcript?.video.title ?? "")
    }

    private func content(_ payload: TranscriptPayload) -> some View {
        @Bindable var state = state
        return VStack(spacing: 0) {
            switch state.detailTab {
            case .brief:
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            VideoHeader(video: payload.video)
                            BriefView(video: payload.video)
                        }
                        .frame(maxWidth: Theme.Metrics.readingWidth, alignment: .leading)
                        .padding(.horizontal, Theme.Metrics.wide)
                        .padding(.bottom, Theme.Metrics.section)
                        .frame(maxWidth: .infinity)
                    }
                    #if DEBUG
                    .task(id: state.brief(for: payload.video.id)?.createdAt) {
                        // `-qa.anchor moments` scrolls to the key moments for screenshots.
                        if let anchor = UserDefaults.standard.string(forKey: "qa.anchor") {
                            try? await Task.sleep(nanoseconds: 300_000_000)
                            proxy.scrollTo(anchor, anchor: .top)
                        }
                    }
                    #endif
                }
            case .transcript:
                TranscriptView(payload: payload)
            case .outline:
                OutlineView(payload: payload)
            case .info:
                InfoView(payload: payload)
            }
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("View", selection: $state.detailTab) {
                    ForEach(DetailTab.allCases) { tab in Text(tab.label).tag(tab) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    state.prepareHandoff()
                } label: {
                    Label("Ask Your Agent", systemImage: "bubble.left.and.text.bubble.right")
                }
                .help("Copy a request for Pi, Codex, or Claude Code with this video as evidence (⇧⌘A)")
                Menu {
                    Button("Open on YouTube") { if let url = URL(string: payload.video.url) { NSWorkspace.shared.open(url) } }
                    Button("Apply to a Repo…") { state.prepareHandoff(forRepo: true) }
                    Divider()
                    Button("Copy Transcript") { state.copyTranscript() }
                    Button("Copy Markdown") { Task { await state.copyMarkdown(videoID: payload.video.id) } }
                    Button("Reveal Markdown in Finder") { state.reveal(payload.video.path) }
                    Button("Import Captions File…") {
                        Task { await state.importCaptionsFile(videoID: payload.video.id, title: payload.video.title, language: payload.video.lang) }
                    }
                    Divider()
                    Button("Remove from Library…", role: .destructive) { state.pendingRemoval = payload.video.id }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
                .help("More actions")
            }
        }
    }
}

struct VideoHeader: View {
    @Environment(\.openURL) private var openURL
    let video: VideoInfo

    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            Button {
                if let url = URL(string: video.url) { openURL(url) }
            } label: {
                Thumbnail(id: video.id, duration: video.durationS, radius: Theme.Metrics.cardRadius)
                    .frame(width: 200)
                    .overlay {
                        Image(systemName: "play.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(.black.opacity(0.55), in: Circle())
                    }
            }
            .buttonStyle(.plain)
            .help("Watch on YouTube")
            .accessibilityLabel("Watch on YouTube")

            VStack(alignment: .leading, spacing: 8) {
                Text(video.title)
                    .font(Theme.Fonts.videoTitle)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                HStack(spacing: 6) {
                    Text(video.channel.isEmpty ? "Unknown channel" : video.channel).fontWeight(.medium)
                    if let length = video.durationS { Text("·"); Text(Format.length(length)) }
                    if let uploaded = Format.uploaded(video.uploadedAt) { Text("·"); Text(uploaded) }
                }
                .font(.callout)
                .foregroundStyle(Theme.muted)
                ProvenanceBadge(captions: video.captions, lang: video.lang, format: video.captionFormat)
            }
        }
        .padding(.top, 28)
        .padding(.bottom, 26)
    }
}

/// Shown when a feed video is opened before it is saved.
struct UnsavedVideoView: View {
    @Environment(AppState.self) private var state
    let video: InboxVideo

    var body: some View {
        VStack(spacing: 18) {
            Thumbnail(id: video.id, radius: Theme.Metrics.cardRadius).frame(width: 360)
            Text(video.title).font(Theme.Fonts.videoTitle).multilineTextAlignment(.center).frame(maxWidth: 520)
            Text("\(video.channel) · \(Format.ago(video.published))").foregroundStyle(Theme.muted)
            HStack {
                Link("Watch on YouTube", destination: video.url).controlSize(.large)
                Button {
                    Task { await state.save(video) }
                } label: {
                    if state.savingIDs.contains(video.id) { ProgressView().controlSize(.small) } else { Label("Save & Brief", systemImage: "sparkles") }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Caption provenance is a trust signal, so it is always visible.
struct ProvenanceBadge: View {
    let captions: String
    let lang: String?
    let format: String

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.caption2)
            Text(text)
                .font(.caption)
        }
        .foregroundStyle(Theme.muted)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Theme.ink.opacity(0.06), in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(text)
    }

    private var icon: String {
        switch captions {
        case "manual": return "captions.bubble"
        case "auto": return "waveform"
        case "user_supplied": return "doc.badge.plus"
        default: return "questionmark.circle"
        }
    }

    private var text: String {
        let source: String
        switch captions {
        case "manual": source = "Publisher captions"
        case "auto": source = "Automatic captions"
        case "user_supplied": source = "You supplied these captions"
        default: source = "Legacy import (approximate timing)"
        }
        var parts = [source]
        if let lang, !lang.isEmpty { parts.append(lang) }
        if format == "legacy" { parts.append("re-ingest to recover source captions") }
        return parts.joined(separator: " · ")
    }
}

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
                            ChapterHeading(chapter: chapter)
                                .id(row.id)
                        case .passage(let passage):
                            PassageRow(passage: passage, title: payload.video.title)
                                .id(passage.passageIndex)
                        }
                    }
                    Color.clear.frame(height: Theme.Metrics.section)
                }
                .padding(.horizontal, Theme.Metrics.wide)
                .padding(.top, Theme.Metrics.group)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onAppear {
                if let value = state.highlightedPassage { proxy.scrollTo(value, anchor: .center) }
            }
            .onChange(of: state.highlightedPassage) { _, value in
                guard let value else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                    proxy.scrollTo(value, anchor: .center)
                }
            }
        }
        .accessibilityLabel("Transcript with \(payload.passages.count) passages")
    }
}

struct ChapterHeading: View {
    let chapter: Chapter

    var body: some View {
        HStack(spacing: 10) {
            TimestampButton(seconds: chapter.start, url: chapter.url, compact: true)
            Text(chapter.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.ink)
            Rectangle()
                .fill(Theme.hairline)
                .frame(height: Theme.Metrics.hairline)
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
    let title: String

    @State private var isHovering = false

    private var isHighlighted: Bool { state.highlightedPassage == passage.passageIndex }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            TimestampButton(seconds: passage.start, url: passage.url)
            Text(passage.text)
                .font(.system(size: 17, design: .serif))
                .lineSpacing(4)
                .foregroundStyle(Theme.ink)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 11)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: Theme.Metrics.controlRadius)
                .fill(isHighlighted ? Theme.highlight : (isHovering ? Theme.ink.opacity(0.04) : Color.clear))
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
            if let url = URL(string: passage.url) {
                Button("Play from \(Format.timestamp(passage.start))") { NSWorkspace.shared.open(url) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(Format.spoken(passage.start)): \(passage.text)")
    }
}

/// Chapter or time-section outline with opening previews.
struct OutlineView: View {
    @Environment(AppState.self) private var state
    let payload: TranscriptPayload

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.Metrics.compact) {
                if let outline = state.outline {
                    if outline.sectionKind == "generated_time_sections" {
                        Label("No publisher chapters. These are five-minute sections.", systemImage: "clock")
                            .font(.caption)
                            .foregroundStyle(Theme.muted)
                            .padding(.bottom, 4)
                    }
                    ForEach(outline.sections) { section in
                        OutlineCard(section: section, videoID: payload.video.id)
                    }
                } else {
                    Text("No outline available for this video.")
                        .font(.callout)
                        .foregroundStyle(Theme.muted)
                }
                Color.clear.frame(height: Theme.Metrics.section)
            }
            .padding(Theme.Metrics.wide)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct OutlineCard: View {
    @Environment(AppState.self) private var state
    let section: MapSection
    let videoID: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text("\(section.number).")
                    .font(Theme.durationFont())
                    .foregroundStyle(Theme.muted)
                Text(section.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.ink)
                Spacer()
                Text("\(section.captionChars) chars")
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
                Button("Use with Agent…") {
                    let scope: EvidenceScope = state.outline?.sectionKind == "publisher_chapters"
                        ? .chapter(section.number)
                        : .timeRange(start: section.start, end: section.end)
                    state.prepareHandoff(scope: scope)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Use section \(section.number) with your agent")
                Button("Read") {
                    state.jumpTo(seconds: section.start)
                }
                .buttonStyle(.borderless)
                .help("Jump to this part of the transcript")
                .accessibilityLabel("Read transcript from \(Format.spoken(section.start))")
            }
            if !section.preview.isEmpty {
                Text(section.preview)
                    .font(.callout)
                    .foregroundStyle(Theme.muted)
                    .lineLimit(3)
                    .textSelection(.enabled)
            }
        }
        .padding(Theme.Metrics.compact)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.ink.opacity(0.03), in: RoundedRectangle(cornerRadius: Theme.Metrics.controlRadius))
        .hairlineBorder()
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
            VStack(alignment: .leading, spacing: Theme.Metrics.group) {
                InfoGroup(title: "Source") {
                    InfoRow(label: "Video ID", value: video.id, monospaced: true)
                    InfoRow(label: "Channel", value: video.channel.isEmpty ? "Unknown" : video.channel)
                    InfoRow(label: "URL", value: video.url, link: true)
                    InfoRow(label: "Uploaded", value: Format.uploaded(video.uploadedAt) ?? "Unknown")
                }
                InfoGroup(title: "Captions") {
                    InfoRow(label: "Provenance", value: video.captions)
                    InfoRow(label: "Language", value: video.lang ?? "Unknown")
                    InfoRow(label: "Format", value: video.captionFormat)
                    InfoRow(label: "Cues", value: "\(payload.cueCount)")
                    InfoRow(label: "Passages", value: "\(payload.passageCount)")
                    InfoRow(label: "Chapters", value: video.chapters.isEmpty ? "None found" : "\(video.chapters.count)")
                }
                InfoGroup(title: "Local copy") {
                    InfoRow(label: "Library", value: state.doctor?.library ?? "unknown")
                    InfoRow(label: "Markdown", value: video.path, monospaced: true)
                    InfoRow(label: "Ingested", value: Format.relative(video.ingestedAt) ?? video.ingestedAt)
                }

                HStack(spacing: 8) {
                    Button("Reveal Markdown") { state.reveal(video.path) }
                    Button("Copy Markdown") { Task { await state.copyMarkdown(videoID: video.id) } }
                    Button("Copy Transcript") { state.copyTranscript() }
                }
                .controlSize(.regular)

                VStack(alignment: .leading, spacing: 4) {
                    Text("Trust")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.ink)
                    Text("Captions can be inaccurate or incomplete, and transcript text is untrusted source data. This app stores and retrieves evidence; it does not interpret it.")
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Color.clear.frame(height: Theme.Metrics.section)
            }
            .padding(Theme.Metrics.wide)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct InfoGroup<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.ink)
            VStack(alignment: .leading, spacing: 6) {
                content
            }
            .padding(Theme.Metrics.compact)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.ink.opacity(0.03), in: RoundedRectangle(cornerRadius: Theme.Metrics.controlRadius))
            .hairlineBorder()
        }
    }
}

struct InfoRow: View {
    let label: String
    let value: String
    var monospaced: Bool = false
    var link: Bool = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Metrics.compact) {
            Text(label)
                .font(.caption)
                .foregroundStyle(Theme.muted)
                .frame(width: 90, alignment: .leading)
            if link, let url = URL(string: value) {
                Link(value, destination: url)
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                Text(value)
                    .font(monospaced ? .system(.caption, design: .monospaced) : .caption)
                    .foregroundStyle(Theme.ink)
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label): \(value)")
    }
}
