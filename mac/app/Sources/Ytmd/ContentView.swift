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
        .sheet(isPresented: $state.showSetupSheet) {
            SetupSheet().environment(state)
        }
        .sheet(isPresented: $state.showOnboarding, onDismiss: { state.onboardingDone = true }) {
            OnboardingSheet().environment(state)
        }
        .setupGate()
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
            Text("Deletes the saved captions and brief. This can’t be undone.")
        }
    }
}

/// Typing in the toolbar searches titles and, from two characters, every
/// saved caption. Title matches use the digest row; passages keep their
/// highlighted words.
struct SearchResultsView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                let titles = state.videos.prefix(Theme.Digest.searchTitleLimit).map(DigestItem.init(saved:))
                if !titles.isEmpty {
                    label("Videos")
                    DigestList(sections: [DigestSection(day: nil, items: titles)], takesFocus: false)
                }
                label(hitsLabel).padding(.top, titles.isEmpty ? 0 : Theme.Metrics.wide)
                if visibleHits.isEmpty {
                    Text(state.searchQuery.count < 2 ? "Keep typing to search what was said." : "No passages match. Search looks for the exact words, so try fewer or plainer ones.")
                        .font(Theme.Fonts.callout)
                        .foregroundStyle(Theme.muted)
                        .padding(.horizontal, Theme.Digest.rowHorizontalPadding)
                        .padding(.vertical, Theme.Metrics.compact)
                }
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(visibleHits.enumerated()), id: \.element.id) { index, hit in
                        if index > 0 {
                            Rectangle().fill(Theme.hairline)
                                .frame(height: Theme.Metrics.hairline)
                                .padding(.leading, Theme.Digest.hairlineInset)
                        }
                        SearchHitRow(hit: hit, query: state.searchQuery)
                    }
                }
            }
            .frame(maxWidth: Theme.Digest.columnWidth, alignment: .leading)
            .padding(.horizontal, Theme.Metrics.wide - Theme.Digest.rowHorizontalPadding)
            .padding(.vertical, Theme.Metrics.group)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Hits found for exactly the words in the search field; older ones never show.
    private var visibleHits: [SearchHit] {
        state.searchHitsQuery == state.searchQuery ? state.searchHits : []
    }

    private var hitsLabel: String {
        let count = visibleHits.count
        guard count > 0 else { return "Said in your library" }
        return "Said in your library · \(count)\(count == Theme.Digest.searchHitLimit ? "+" : "")"
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .sectionLabelStyle()
            .padding(.horizontal, Theme.Digest.rowHorizontalPadding)
            .padding(.bottom, Theme.Metrics.compact / 2)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A passage that matched: thumbnail, green start time, video title, then
/// the passage with every query word emphasised.
struct SearchHitRow: View {
    @Environment(AppState.self) private var state
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let hit: SearchHit
    let query: String
    @State private var hovering = false

    var body: some View {
        Button {
            Task { await state.open(hit: hit) }
        } label: {
            HStack(alignment: .top, spacing: Theme.Digest.columnSpacing) {
                Thumbnail(id: hit.videoId)
                    .frame(width: Theme.Digest.thumbnailWidth, height: Theme.Digest.thumbnailHeight)
                    .opacity(hovering ? 1 : Theme.Digest.thumbnailRestingOpacity)
                VStack(alignment: .leading, spacing: Theme.Digest.lineSpacing) {
                    HStack(alignment: .firstTextBaseline, spacing: Theme.Digest.verdictSpacing) {
                        Text(Format.timestamp(hit.start))
                            .font(Theme.Fonts.time)
                            .foregroundStyle(Theme.green)
                        Text(hit.title)
                            .font(Theme.Fonts.callout)
                            .foregroundStyle(Theme.muted)
                            .lineLimit(1)
                    }
                    Text(highlighted)
                        .font(Theme.Fonts.body)
                        .foregroundStyle(Theme.muted)
                        .lineSpacing(Theme.Digest.bodyLineSpacing)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, Theme.Digest.rowVerticalPadding)
            .padding(.horizontal, Theme.Digest.rowHorizontalPadding)
            .background(hovering ? Theme.well : .clear, in: RoundedRectangle(cornerRadius: Theme.Metrics.controlRadius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Theme.motion(reduceMotion), value: hovering)
        .accessibilityLabel("\(hit.title), \(Format.spoken(hit.start)): \(hit.text)")
        .accessibilityHint("Opens the transcript at this passage")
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
                result[range].font = Theme.Fonts.body.weight(.semibold)
                result[range].foregroundColor = Theme.ink
                searchStart = range.upperBound
            }
        }
        return result
    }
}
