import SwiftUI
import YtmdIntegration

/// One video: the player and its brief, with the moments and a following
/// transcript beside them. Transcript, Outline, and Details are one click away.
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
        return Group {
            switch state.detailTab {
            case .brief: VideoPage(payload: payload)
            case .transcript: TranscriptView(payload: payload)
            case .outline: OutlineView(payload: payload)
            case .info: InfoView(payload: payload)
            }
        }
        .spaceTogglesPlayback { state.togglePlayback() }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("View", selection: $state.detailTab) {
                    ForEach(DetailTab.allCases) { tab in Text(tab.label).tag(tab) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help("Brief (⇧⌘B), Transcript (⇧⌘T), Outline, or Details")
            }
            ToolbarItem(placement: .primaryAction) { VideoMoreMenu(video: payload.video) }
        }
    }
}

/// The video page proper: two columns when there is room, stacked otherwise.
private struct VideoPage: View {
    #if DEBUG
    @Environment(AppState.self) private var state
    #endif
    let payload: TranscriptPayload

    @State private var width: CGFloat = 0

    /// One stable tree for both layouts: the main column (with the player)
    /// keeps its identity, and only the sidebar moves between beside and
    /// below. Crossing the breakpoint never reloads the player.
    var body: some View {
        let wide = width >= Theme.Player.twoColumnWidth
        let sidebar = min(max(width * Theme.Player.sidebarShare, Theme.Player.sidebarMinWidth), Theme.Player.sidebarMaxWidth)
        HStack(alignment: .top, spacing: 0) {
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: Theme.Metrics.wide) {
                        main
                        if !wide {
                            Divider()
                            PlayerSidebar(payload: payload, stacked: true)
                        }
                    }
                    .padding(Theme.Metrics.wide)
                }
                .frame(minWidth: wide ? Theme.Player.mainMinWidth : 0)
                #if DEBUG
                .task(id: state.brief(for: payload.video.id)?.createdAt) {
                    // `-qa.anchor moments` scrolls to the brief's moments for screenshots.
                    guard let anchor = UserDefaults.standard.string(forKey: "qa.anchor") else { return }
                    try? await Task.sleep(for: .milliseconds(300))
                    reader.scrollTo(anchor, anchor: .top)
                }
                #endif
            }
            if wide {
                Divider()
                PlayerSidebar(payload: payload)
                    .padding(.horizontal, Theme.Metrics.group)
                    .padding(.top, Theme.Metrics.wide)
                    .frame(width: sidebar)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    private var main: some View {
        VStack(alignment: .leading, spacing: Theme.Metrics.group) {
            PlayerView(videoID: payload.video.id)
            VideoHeader(video: payload.video)
            BriefView(video: payload.video)
                .frame(maxWidth: Theme.Metrics.readingWidth, alignment: .leading)
                .padding(.top, Theme.Metrics.compact)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Title, then channel · length · date and where the captions came from.
struct VideoHeader: View {
    let video: VideoInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(video.title)
                .font(Theme.Fonts.title)
                .tracking(-0.2)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Text(metadata)
                .font(Theme.Fonts.callout)
                .foregroundStyle(Theme.muted)
                .help("Captions: \(CaptionProvenance.describe(captions: video.captions, lang: video.lang, format: video.captionFormat))")
        }
        .frame(maxWidth: Theme.Metrics.readingWidth, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var metadata: String {
        var parts = [video.channel.isEmpty ? "Unknown channel" : video.channel]
        if let length = video.durationS { parts.append(Format.length(length)) }
        if let uploaded = Format.uploaded(video.uploadedAt) { parts.append(uploaded) }
        parts.append(CaptionProvenance.short(video.captions))
        return parts.joined(separator: " · ")
    }
}

/// Everything that isn't reading or watching: agents, repos, export.
private struct VideoMoreMenu: View {
    @Environment(AppState.self) private var state
    let video: VideoInfo

    var body: some View {
        Menu {
            Button("Ask Your Agent…") { state.prepareHandoff() }
            Button("Apply to a Repo…") { state.prepareHandoff(forRepo: true) }
            Divider()
            Button("Open on YouTube") {
                if let url = PlayerTimestamp.youtubeURL(video.id, at: state.playerVideoID == video.id ? state.playhead : 0) {
                    NSWorkspace.shared.open(url)
                }
            }
            Button("Copy Transcript") { state.copyTranscript() }
            Button("Copy Markdown") { Task { await state.copyMarkdown(videoID: video.id) } }
            Button("Reveal Markdown in Finder") { state.reveal(video.path) }
            Button("Import Captions File…") {
                Task { await state.importCaptionsFile(videoID: video.id, title: video.title, language: video.lang) }
            }
            Divider()
            Button("Remove from Library…", role: .destructive) { state.pendingRemoval = video.id }
        } label: {
            Label("More", systemImage: "ellipsis.circle")
        }
        .help("Ask your agent, apply to a repo, and more")
        .accessibilityLabel("More actions")
    }
}

/// Shown when a feed video is opened before it is saved.
struct UnsavedVideoView: View {
    @Environment(AppState.self) private var state
    let video: InboxVideo

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Metrics.group) {
                PlayerView(videoID: video.id)
                VStack(alignment: .leading, spacing: 6) {
                    Text(video.title).font(Theme.Fonts.title).tracking(-0.2).fixedSize(horizontal: false, vertical: true)
                    Text("\(video.channel) · \(Format.ago(video.published))").font(Theme.Fonts.callout).foregroundStyle(Theme.muted)
                }
                Text("Save it to keep the captions and get a brief.")
                    .font(Theme.Fonts.callout)
                    .foregroundStyle(Theme.muted)
                Button {
                    Task { await state.save(video) }
                } label: {
                    if state.savingIDs.contains(video.id) { ProgressView().controlSize(.small) } else { Text("Save & Brief") }
                }
                .buttonStyle(.borderedProminent)
                .disabled(state.savingIDs.contains(video.id))
            }
            .frame(maxWidth: Theme.Metrics.readingWidth, alignment: .leading)
            .padding(Theme.Metrics.wide)
            .frame(maxWidth: .infinity)
        }
        .spaceTogglesPlayback { state.togglePlayback() }
    }
}

/// Caption provenance is a trust signal, so it is named on every video page.
enum CaptionProvenance {
    static func short(_ captions: String) -> String {
        switch captions {
        case "manual": return "Publisher captions"
        case "auto": return "Automatic captions"
        case "user_supplied": return "Your captions"
        default: return "Legacy import"
        }
    }

    static func describe(captions: String, lang: String?, format: String) -> String {
        var parts = [captions == "user_supplied" ? "You supplied these captions" : short(captions)]
        if captions != "manual", captions != "auto", captions != "user_supplied" { parts[0] += " (approximate timing)" }
        if let lang, !lang.isEmpty { parts.append(lang) }
        if format == "legacy" { parts.append("re-ingest to recover source captions") }
        return parts.joined(separator: " · ")
    }
}
