import AppKit
import SwiftUI

/// Reaches the hosting window once, to declare its minimum size. SwiftUI's
/// `minHeight` on root content is unreliable inside a NavigationSplitView.
struct WindowConfigurator: NSViewRepresentable {
    let configure: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async {
            if let window = view.window { configure(window) }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            if let window = nsView.window { configure(window) }
        }
    }
}

struct ContentView: View {
    @Environment(AppState.self) private var state
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var columns = NavigationSplitViewVisibility.all

    var body: some View {
        @Bindable var state = state
        NavigationSplitView(columnVisibility: $columns) {
            LibrarySidebar()
                .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 300)
        } detail: {
            NavigationStack(path: $state.path) {
                Group {
                    if state.isSearching {
                        SearchResultsView()
                    } else {
                        switch state.destination {
                        case .inbox: InboxView()
                        case .library: LibraryView()
                        case .channel(let id): ChannelView(channel: id)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Theme.paper)
                .navigationDestination(for: String.self) { id in
                    VideoDetailView(id: id)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .background(Theme.paper)
                }
            }
        }
        .background(
            WindowConfigurator { window in
                window.minSize = NSSize(width: 860, height: 560)
                #if DEBUG
                if let look = UserDefaults.standard.string(forKey: "qa.appearance") {
                    NSApp.appearance = NSAppearance(named: look == "light" ? .aqua : .darkAqua)
                }
                // `-qa.frame 1240x1100` sizes the window for screenshots.
                if let frame = UserDefaults.standard.string(forKey: "qa.frame"),
                   case let parts = frame.split(separator: "x").compactMap({ Double($0) }), parts.count == 2,
                   window.frame.size != NSSize(width: parts[0], height: parts[1]) {
                    window.setFrame(NSRect(x: 40, y: 0, width: parts[0], height: parts[1]), display: true)
                }
                #endif
            }
            .frame(width: 0, height: 0)
        )
        .searchable(text: $state.searchText, placement: .toolbar, prompt: "Search titles and what was said")
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    state.showAddSheet = true
                } label: {
                    Label("Add Video", systemImage: "plus")
                }
                .help("Save a YouTube video by link (⌘N)")
            }
        }
        .modifier(DecisionReview())
        .tint(Theme.green)
        .overlay(alignment: .bottom) {
            if let banner = state.banner {
                BannerView(banner: banner)
                    .environment(state)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(Theme.motion(reduceMotion), value: state.banner)
        .sheet(isPresented: $state.showAddSheet, onDismiss: { state.addVideoURL = "" }) {
            AddVideoSheet(prefill: state.addVideoURL)
                .environment(state)
        }
        .sheet(isPresented: $state.showFollowSheet) {
            FollowChannelSheet().environment(state)
        }
        .sheet(item: $state.handoff) { handoff in
            Group {
                if state.repoHandoff { RepoComposer(handoff: handoff) }
                else { AgentHandoffView(handoff: handoff) }
            }.environment(state)
        }
        .confirmationDialog(
            "Remove “\(state.pendingRemoval.flatMap { state.savedVideo($0)?.title } ?? "this video")”?",
            isPresented: Binding(get: { state.pendingRemoval != nil }, set: { if !$0 { state.pendingRemoval = nil } }),
            titleVisibility: .visible
        ) {
            Button("Remove from Library", role: .destructive) {
                if let id = state.pendingRemoval, let video = state.savedVideo(id) {
                    Task {
                        await state.remove(videoID: id, title: video.title)
                        if state.path.last == id { state.path = [] }
                    }
                }
                state.pendingRemoval = nil
            }
            Button("Keep", role: .cancel) { state.pendingRemoval = nil }
        } message: {
            Text("Deletes the saved captions, its brief, and generated Markdown. It cannot be undone.")
        }
    }
}

/// Typing in the toolbar searches titles and, from two characters, every
/// saved caption. Results are grouped so both are visible at once.
struct SearchResultsView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                let titles = state.videos
                if !titles.isEmpty {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Videos").sectionLabelStyle()
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: Theme.Metrics.gridMin), spacing: 22, alignment: .top)], alignment: .leading, spacing: 24) {
                            ForEach(titles.prefix(8)) { video in
                                VideoCard(item: CardItem(id: video.id, title: video.title, channel: video.channel, duration: video.durationS, date: nil, feedVideo: nil))
                            }
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(state.searchHits.isEmpty ? "Said in your library" : "Said in your library · \(state.searchHits.count)\(state.searchHits.count == 40 ? "+" : "")")
                        .sectionLabelStyle().padding(.bottom, 6)
                    if state.searchHits.isEmpty {
                        Text(state.searchQuery.count < 2 ? "Keep typing to search what was said." : "No passages match. Search looks for the exact words, so try fewer or plainer ones.")
                            .foregroundStyle(Theme.muted)
                            .padding(.vertical, 8)
                    }
                    ForEach(state.searchHits) { hit in
                        SearchHitRow(hit: hit, query: state.searchQuery)
                        Divider()
                    }
                }
            }
            .frame(maxWidth: 860, alignment: .leading)
            .padding(.horizontal, Theme.Metrics.wide)
            .padding(.vertical, 22)
        }
    }
}

struct SearchHitRow: View {
    @Environment(AppState.self) private var state
    let hit: SearchHit
    let query: String
    @State private var hovering = false

    var body: some View {
        Button {
            Task { await state.open(hit: hit) }
        } label: {
            HStack(alignment: .top, spacing: 14) {
                Thumbnail(id: hit.videoId).frame(width: 112)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text(Format.timestamp(hit.start))
                            .font(Theme.durationFont().weight(.semibold))
                            .foregroundStyle(Theme.green)
                        Text(hit.title).font(.callout.weight(.semibold)).lineLimit(1)
                    }
                    Text(highlighted)
                        .font(.system(.callout, design: .serif))
                        .foregroundStyle(Theme.ink.opacity(0.85))
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 8)
            .background(hovering ? Theme.well : .clear, in: RoundedRectangle(cornerRadius: Theme.Metrics.controlRadius))
            .padding(.horizontal, -8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel("\(hit.title), \(Format.spoken(hit.start)): \(hit.text)")
    }

    /// The matching passage, trimmed to start near the first match, with every
    /// query word in bold. Inline cue timestamps are dropped.
    private var highlighted: AttributedString {
        var text = hit.text.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: #"\[\d+(:\d{2}){1,2}\]\s*"#, with: "", options: .regularExpression)
        let first = query.lowercased().split(separator: " ").compactMap { text.lowercased().range(of: String($0))?.lowerBound }.min()
        if let first, text.distance(from: text.startIndex, to: first) > 90 {
            let start = text.index(first, offsetBy: -70)
            let space = text[start...].firstIndex(of: " ") ?? start
            text = "…" + text[space...].trimmingCharacters(in: .whitespaces)
        }
        if text.count > 240 { text = String(text.prefix(240)) + "…" }
        var result = AttributedString(text)
        for word in query.lowercased().split(separator: " ") where word.count > 1 {
            var searchStart = result.startIndex
            while let range = result[searchStart...].range(of: String(word), options: .caseInsensitive) {
                result[range].inlinePresentationIntent = .stronglyEmphasized
                result[range].foregroundColor = Theme.ink
                searchStart = range.upperBound
            }
        }
        return result
    }
}
