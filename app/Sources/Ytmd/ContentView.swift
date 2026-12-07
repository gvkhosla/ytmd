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
        .modifier(DecisionReview())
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
        .sheet(item: $state.handoff) { handoff in
            Group {
                if state.repoHandoff { RepoComposer(handoff: handoff) }
                else { AgentHandoffView(handoff: handoff) }
            }.environment(state)
        }
    }
}

/// First run, or a library that exists but holds nothing yet.
struct EmptyLibraryView: View {
    @Environment(AppState.self) private var state
    @State private var example = false

    var body: some View {
        VStack(spacing: Theme.Metrics.group) {
            Image(systemName: "text.book.closed")
                .font(.largeTitle.weight(.light))
                .foregroundStyle(Theme.muted)
                .accessibilityHidden(true)
            VStack(spacing: 6) {
                Text("Your reading desk")
                    .font(.system(size: 36, weight: .medium, design: .serif))
                    .foregroundStyle(Theme.ink)
                Text("Save a talk. Read at your own pace. Take an idea back to your repo.")
                    .font(.callout)
                    .foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            Button("Add a video…") { state.showAddSheet = true }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(Theme.green)
            Button("Explore a worked example") { example = true }
                .sheet(isPresented: $example) {
                    VStack(alignment: .leading, spacing: 16) {
                        Label("WORKED EXAMPLE  /  YTMD CLI", systemImage: "doc.text").font(.caption.weight(.semibold)).foregroundStyle(Theme.green)
                        Text("Save the bundle. Don’t print it twice.").font(.title.weight(.semibold))
                        Text("A context-engineering talk recommends keeping a path instead of a long tool result. Does writing a ytmd bundle to disk already do that?")
                        Divider(); Text("What the code did").font(.headline); Text("One real run saved 18,226 bytes and printed another 18,324. For a path-only handoff, redirect stdout rather than changing the default for everyone.")
                        Link("Inspect the timestamp, code, and reproduction ↗", destination: URL(string: "https://github.com/gvkhosla/ytmd/issues/1")!); Divider(); Button("Done") { example = false }.keyboardShortcut(.cancelAction)
                    }.padding(28).frame(width: 480)
                }
            VStack(alignment: .leading, spacing: 4) {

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
            Image(systemName: "bookmark").font(.title).foregroundStyle(Theme.green).accessibilityHidden(true)
            Text("Reading desk").font(.system(size: 36, weight: .medium, design: .serif))
            if let first = state.videos.first {
                Text(first.title).font(.title3).multilineTextAlignment(.center).frame(maxWidth: 380)
                Button("Open video") { Task { await state.select(first.id) } }.buttonStyle(.borderedProminent)
            } else {
                Text("Choose a video from the library.").foregroundStyle(.secondary)
            }
            if state.searchScope == .transcripts && state.searchHits.isEmpty && !state.searchText.isEmpty {
                Text("No transcript matches yet. Search is lexical: try fewer or plainer words.")
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
            }
        }
        .padding(Theme.Metrics.section)
    }
}
