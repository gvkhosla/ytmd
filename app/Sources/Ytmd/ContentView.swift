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

    var body: some View {
        @Bindable var state = state
        NavigationSplitView {
            LibrarySidebar()
                .navigationSplitViewColumnWidth(min: 260, ideal: 320, max: 420)
        } detail: {
            // The detail pane is pinned to the space it is given. A transcript
            // ScrollView otherwise reports its whole content height as its ideal
            // size, which pushes both panes' headers out of the window.
            GeometryReader { proxy in
                Group {
                    if state.showingInbox {
                        InboxView()
                    } else if state.videos.isEmpty && state.searchText.isEmpty && state.doctor?.videos == 0 {
                        EmptyLibraryView()
                    } else if state.transcript == nil {
                        NoSelectionView()
                    } else {
                        VideoDetailView()
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                .background(Theme.paper)
            }
        }
        .background(
            WindowConfigurator { window in
                window.minSize = NSSize(width: 900, height: 560)
            }
            .frame(width: 0, height: 0)
        )
        .searchable(text: $state.searchText, placement: .sidebar, prompt: "Search titles or transcripts")
        .onSubmit(of: .search) {
            Task { await state.performSearch() }
        }
        .tint(Theme.green)
        .overlay(alignment: .bottom) {
            if let banner = state.banner {
                BannerView(banner: banner)
                    .environment(state)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: state.banner)
        .sheet(isPresented: $state.showAddSheet, onDismiss: { state.addVideoURL = "" }) {
            AddVideoSheet(prefill: state.addVideoURL)
                .environment(state)
        }
    }
}

/// First run, or a library that exists but holds nothing yet.
struct EmptyLibraryView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(spacing: Theme.Metrics.group) {
            Image(systemName: "text.book.closed")
                .font(.largeTitle.weight(.medium))
                .foregroundStyle(Theme.muted)
            VStack(spacing: 6) {
                Text("Nothing saved yet")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Theme.ink)
                Text("Paste a YouTube URL to keep its captions locally, then read and search them at any speed.")
                    .font(.callout)
                    .foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            Button("Add a video…") { state.showAddSheet = true }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(Theme.green)
            VStack(alignment: .leading, spacing: 4) {
                Text("Library: \(state.doctor?.library ?? "unknown")")
                if let problem = state.doctor?.ytDlpError {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Theme.ink)
                }
            }
            .font(.caption)
            .foregroundStyle(Theme.muted)
            .padding(.top, Theme.Metrics.compact)
        }
        .padding(Theme.Metrics.section)
        .accessibilityElement(children: .contain)
    }
}

struct NoSelectionView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(spacing: Theme.Metrics.compact) {
            Image(systemName: "text.alignleft")
                .font(.largeTitle.weight(.medium))
                .foregroundStyle(Theme.muted)
            Text("Choose a video")
                .font(.title3.weight(.semibold))
                .foregroundStyle(Theme.ink)
            Text("Transcripts are timestamped passages. Every timestamp opens YouTube at that second.")
                .font(.callout)
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
            if state.searchScope == .transcripts && state.searchHits.isEmpty && !state.searchText.isEmpty {
                Text("No transcript matches yet. Search is lexical: try fewer or plainer words.")
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
            }
        }
        .padding(Theme.Metrics.section)
    }
}
