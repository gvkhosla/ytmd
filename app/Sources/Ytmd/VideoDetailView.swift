import SwiftUI

struct VideoDetailView: View {
    @Environment(AppState.self) private var state
    @State private var confirmingRemoval = false

    var body: some View {
        @Bindable var state = state
        if let payload = state.transcript {
            // Leading alignment keeps the section picker, header, and reading
            // column on the same left edge.
            VStack(alignment: .leading, spacing: 0) {
                header(payload)
                Divider().overlay(Theme.hairline)
                Picker("Section", selection: $state.detailTab) {
                    ForEach(DetailTab.allCases) { tab in
                        Text(tab.label).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, Theme.Metrics.wide)
                .padding(.vertical, 10)
                .frame(maxWidth: 340, alignment: .leading)
                .accessibilityLabel("Video detail section")

                Divider().overlay(Theme.hairline)
                content(payload)
            }
            .confirmationDialog(
                "Remove “\(payload.video.title)”?",
                isPresented: $confirmingRemoval,
                titleVisibility: .visible
            ) {
                Button("Remove from Library", role: .destructive) {
                    Task { await state.remove(videoID: payload.video.id, title: payload.video.title) }
                }
                Button("Keep", role: .cancel) {}
            } message: {
                Text("Deletes the saved captions and generated Markdown for this video. It cannot be undone.")
            }
        }
    }

    private func header(_ payload: TranscriptPayload) -> some View {
        let video = payload.video
        return VStack(alignment: .leading, spacing: 10) {
            Text(video.title)
                .font(.title2.weight(.semibold))
                .foregroundStyle(Theme.ink)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                if !video.channel.isEmpty {
                    Text(video.channel).fontWeight(.medium)
                }
                if let duration = video.durationS {
                    Text("·")
                    Text(Format.timestamp(duration)).font(Theme.durationFont())
                }
                Text("·")
                ProvenanceBadge(captions: video.captions, lang: video.lang, format: video.captionFormat)
                if let uploaded = Format.uploaded(video.uploadedAt) {
                    Text("·")
                    Text("Uploaded \(uploaded)")
                }
                Spacer()
            }
            .font(.caption)
            .foregroundStyle(Theme.muted)

            HStack(spacing: 8) {
                Button {
                    if let url = URL(string: video.url) { NSWorkspace.shared.open(url) }
                } label: {
                    Label("Open on YouTube", systemImage: "play.rectangle")
                }
                .help("Open this video on YouTube")

                Menu {
                    Button("Copy Transcript") { state.copyTranscript() }
                    Button("Copy Markdown") { Task { await state.copyMarkdown(videoID: video.id) } }
                    Divider()
                    Button("Reveal Markdown in Finder") { state.reveal(video.path) }
                    Button("Import Captions File…") {
                        Task { await state.importCaptionsFile(videoID: video.id, title: video.title, language: video.lang) }
                    }
                    Divider()
                    Button("Remove from Library…", role: .destructive) { confirmingRemoval = true }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("More actions for this video")

                Spacer()

                Text("\(payload.passageCount) passages · \(payload.cueCount) caption cues")
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
            }
            .controlSize(.regular)
        }
        .padding(.horizontal, Theme.Metrics.wide)
        .padding(.vertical, Theme.Metrics.group)
    }

    @ViewBuilder
    private func content(_ payload: TranscriptPayload) -> some View {
        switch state.detailTab {
        case .transcript:
            TranscriptView(payload: payload)
        case .outline:
            OutlineView(payload: payload)
        case .info:
            InfoView(payload: payload)
        }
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

    private var rows: [Row] {
        var rows: [Row] = []
        var seen: Set<Int> = []
        for passage in payload.passages {
            for number in passage.chapters where !seen.contains(number) {
                if let chapter = payload.video.chapters.first(where: { $0.number == number }) {
                    seen.insert(number)
                    rows.append(.chapter(chapter))
                }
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
            .onChange(of: state.highlightedPassage) { _, value in
                guard let value else { return }
                withAnimation(.easeInOut(duration: 0.25)) {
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
                .font(.body)
                .foregroundStyle(Theme.ink)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if isHovering {
                Button {
                    state.copyPassage(passage)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .help("Copy this passage")
                .accessibilityLabel("Copy passage from \(Format.spoken(passage.start))")
            }
        }
        .padding(.vertical, 7)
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
                Button("Read") {
                    state.detailTab = .transcript
                    if let match = state.transcript?.passages.last(where: { $0.start <= section.start + 0.001 }) {
                        state.highlightedPassage = match.passageIndex
                    }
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
