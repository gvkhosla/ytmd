import SwiftUI

/// The library list, or — when the search scope asks for it — transcript hits.
struct LibrarySidebar: View {
    @Environment(AppState.self) private var state
    @State private var selectedHit: String?
    @State private var pendingRemoval: VideoSummary?

    var body: some View {
        @Bindable var state = state
        VStack(spacing: 0) {
            header
            Divider().overlay(Theme.hairline)
            if state.searchScope == .titles {
                libraryList
            } else {
                hitList
            }
            Divider().overlay(Theme.hairline)
            footer
        }
        .background(.regularMaterial)
        .confirmationDialog(
            pendingRemoval.map { "Remove “\($0.title)”?" } ?? "Remove this video?",
            isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
            titleVisibility: .visible
        ) {
            Button("Remove from Library", role: .destructive) {
                if let video = pendingRemoval {
                    Task { await state.remove(videoID: video.id, title: video.title) }
                }
                pendingRemoval = nil
            }
            Button("Keep", role: .cancel) { pendingRemoval = nil }
        } message: {
            Text("Deletes the saved captions and generated Markdown for this video. It cannot be undone.")
        }
    }

    private var header: some View {
        @Bindable var state = state
        return VStack(alignment: .leading, spacing: 10) {
            Picker("View", selection: $state.showingInbox) {
                Label("Inbox", systemImage: "tray").tag(true)
                Label("Library", systemImage: "books.vertical").tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("Inbox or Library")

            Divider()

            Picker("Search scope", selection: $state.searchScope) {
                ForEach(SearchScope.allCases) { scope in
                    Text(scope.label).tag(scope)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("Search scope")
            .accessibilityHint("Titles filters your library, Transcripts searches every saved caption, This Video searches the open video.")

            Text(subtitle)
                .font(.caption)
                .foregroundStyle(Theme.muted)
        }
        .padding(.horizontal, Theme.Metrics.compact)
        .padding(.vertical, 10)
    }

    private var subtitle: String {
        switch state.searchScope {
        case .titles:
            let count = state.videos.count
            return state.searchText.isEmpty
                ? "\(count) video\(count == 1 ? "" : "s")"
                : "\(count) match\(count == 1 ? "" : "es")"
        case .transcripts:
            if state.searchText.trimmingCharacters(in: .whitespaces).count < 2 {
                return "Type at least two characters"
            }
            let count = state.searchHits.count
            return "\(count) passage match\(count == 1 ? "" : "es")"
        case .thisVideo:
            if state.selection == nil { return "Open a video first" }
            let count = state.searchHits.count
            return state.searchText.trimmingCharacters(in: .whitespaces).count < 2 ? "Search the open video" : "\(count) passage match\(count == 1 ? "" : "es")"
        }
    }

    @ViewBuilder
    private var libraryList: some View {
        @Bindable var state = state
        List(selection: Binding(
            get: { state.selection },
            set: { value in Task { await state.select(value) } }
        )) {
            ForEach(state.videos) { video in
                VideoRow(video: video)
                    .tag(video.id)
                    .contextMenu {
                        Button("Open on YouTube") {
                            if let url = URL(string: video.url) { NSWorkspace.shared.open(url) }
                        }
                        Button("Copy Markdown") { Task { await state.copyMarkdown(videoID: video.id) } }
                        Button("Reveal Markdown in Finder") { state.reveal(video.path) }
                        Divider()
                        Button("Remove from Library…", role: .destructive) {
                            pendingRemoval = video
                        }
                    }
            }
        }
        .listStyle(.sidebar)
        .overlay {
            if state.videos.isEmpty {
                Text(state.searchText.isEmpty ? "No saved videos yet." : "No titles match.")
                    .font(.callout)
                    .foregroundStyle(Theme.muted)
                    .padding()
            }
        }
    }

    @ViewBuilder
    private var hitList: some View {
        List(selection: $selectedHit) {
            ForEach(state.searchHits) { hit in
                SearchHitRow(hit: hit)
                    .tag(hit.id)
            }
        }
        .listStyle(.sidebar)
        .onChange(of: selectedHit) { _, value in
            guard let value, let hit = state.searchHits.first(where: { $0.id == value }) else { return }
            Task { await state.open(hit: hit) }
        }
        .overlay {
            if state.searchHits.isEmpty {
                Text(state.searchText.trimmingCharacters(in: .whitespaces).count < 2
                     ? "Type at least two characters to search captions."
                     : "No matches. Search is lexical — try fewer, plainer words.")
                    .font(.callout)
                    .foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.center)
                    .padding()
            }
        }
    }

    private var footer: some View {
        @Bindable var state = state
        return HStack(spacing: 8) {
            Button {
                state.showAddSheet = true
            } label: {
                Label("Add Video", systemImage: "plus")
            }
            .buttonStyle(.borderless)
            .help("Save a YouTube video's captions (⌘N)")
            .accessibilityLabel("Add a video")

            Spacer()

            if let doctor = state.doctor {
                Text("\(doctor.videos) saved · \(doctor.passages) passages")
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
                    .accessibilityLabel("\(doctor.videos) saved videos, \(doctor.passages) transcript passages")
            }

            Button {
                Task { await state.reload() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help("Reload the library (⌘R)")
            .accessibilityLabel("Reload the library")
        }
        .padding(.horizontal, Theme.Metrics.compact)
        .padding(.vertical, 8)
    }
}

struct VideoRow: View {
    let video: VideoSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(video.title)
                .font(.callout.weight(.medium))
                .foregroundStyle(Theme.ink)
                .lineLimit(2)
            HStack(spacing: 6) {
                Text(video.channel.isEmpty ? "Unknown channel" : video.channel)
                    .lineLimit(1)
                if let duration = video.durationS {
                    Text("·").foregroundStyle(Theme.muted.opacity(0.6))
                    Text(Format.timestamp(duration))
                        .font(Theme.durationFont())
                }
                if video.hasChapters {
                    Image(systemName: "list.bullet.indent")
                        .accessibilityLabel("Has chapters")
                }
            }
            .font(.caption)
            .foregroundStyle(Theme.muted)
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilitySummary)
    }

    private var accessibilitySummary: String {
        var parts = [video.title, video.channel.isEmpty ? "unknown channel" : video.channel]
        if let duration = video.durationS {
            parts.append(Format.spoken(duration))
        }
        if video.hasChapters {
            parts.append("has chapters")
        }
        return parts.joined(separator: ", ")
    }
}

struct SearchHitRow: View {
    let hit: SearchHit

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(Format.timestamp(hit.start))
                    .font(Theme.durationFont())
                    .foregroundStyle(Theme.green)
                    .monospacedDigit()
                Text(hit.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
            }
            Text(snippet)
                .font(.caption)
                .foregroundStyle(Theme.muted)
                .lineLimit(3)
            if hit.matchCount > 1 {
                Text("\(hit.matchCount) matches in this passage")
                    .font(.caption2)
                    .foregroundStyle(Theme.muted)
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(hit.title), \(Format.spoken(hit.start)): \(snippet)")
    }

    private var snippet: String {
        let text = hit.displayText.replacingOccurrences(of: "\n", with: " ")
        return String(text.prefix(220))
    }
}
