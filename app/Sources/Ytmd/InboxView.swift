import SwiftUI
import UniformTypeIdentifiers

struct InboxView: View {
    @Environment(AppState.self) private var state
    @AppStorage("inboxFollowedChannels") private var storedChannels = ""
    @State private var input = ""
    @State private var feeds: [PublicChannelFeed] = []
    @State private var failedIDs = Set<String>()
    @State private var isLoading = false
    @State private var refresh = 0
    @State private var choosingFile = false
    @State private var managing = false
    @State private var formError: String?
    @FocusState private var editingChannel: Bool

    private var channels: [String] {
        var seen = Set<String>()
        return Array(storedChannels.split(separator: ",").map(String.init)
            .filter { PublicChannelFeed.validChannelID($0) && seen.insert($0).inserted }
            .prefix(PublicChannelFeed.maximumChannels))
    }

    private var recent: [InboxVideo] {
        let now = Date()
        return PublicChannelFeed.recent(feeds, since: now.addingTimeInterval(-7 * 24 * 60 * 60), now: now)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Metrics.wide) {
                header
                if channels.isEmpty {
                    channelControls
                    message("Start with a channel you trust", "New public uploads will appear here. Nothing is imported into your library until you choose to save it.")
                } else {
                    uploads
                    DisclosureGroup("Manage followed channels (\(channels.count))", isExpanded: $managing) {
                        channelControls.padding(.top, Theme.Metrics.compact)
                    }
                    .tint(Theme.ink)
                }
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(.horizontal, Theme.Metrics.wide)
            .padding(.vertical, Theme.Metrics.section)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .task(id: channels.map { $0 + "," }.joined() + String(refresh)) { await loadChannels(channels) }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                let ids = try PublicChannelFeed.importedChannels(from: file.read(upToCount: 4097) ?? Data())
                follow(ids)
            } catch {
                formError = (error as? InboxFeedError)?.errorDescription ?? "The channel list couldn’t be opened. Choose a readable JSON file."
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Theme.Metrics.compact) {
            Text("Inbox").font(.largeTitle)
                .accessibilityAddTraits(.isHeader)
            Text("New uploads from channels you follow here. Follow without signing in, then save captions for anything you want to read or search later.")
                .font(.body)
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                state.showAddSheet = true
            } label: {
                Label("Add a video…", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, Theme.Metrics.compact / 2)
        }
    }

    private var uploads: some View {
        VStack(alignment: .leading, spacing: Theme.Metrics.compact) {
            Divider()
            HStack(alignment: .firstTextBaseline) {
                Text("Last 7 days").font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    refresh += 1
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(isLoading)
                .accessibilityLabel("Refresh Inbox")
            }
            if isLoading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                    Text("Checking public feeds…").foregroundStyle(Theme.muted)
                }.font(.callout)
            }
            if !failedIDs.isEmpty {
                message("Some feeds couldn’t load", "\(failedIDs.count) of \(channels.count) channels couldn’t be reached. You can refresh or check their addresses under Manage followed channels.")
            }
            if recent.isEmpty && !isLoading && !feeds.isEmpty {
                message("No uploads in the last seven days", "Older videos can still be added by pasting a video link.")
            }
            // Rows are inexpensive and bounded by the small number of public feeds.
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(recent) { video in
                    uploadRow(video)
                    Divider()
                }
            }
        }
    }

    private func uploadRow(_ video: InboxVideo) -> some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text(video.title).font(.body.weight(.medium)).lineLimit(3)
                Text("\(video.channel) · \(video.published.formatted(.dateTime.month(.abbreviated).day()))")
                    .font(.callout).foregroundStyle(Theme.muted).lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)

            Link(destination: video.url) {
                Image(systemName: "arrow.up.right.square")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .help("Open on YouTube")
            .accessibilityLabel("Open \(video.title) on YouTube")

            if state.videos.contains(where: { $0.id == video.id }) || state.selection == video.id {
                Button("Read") { Task { await state.select(video.id) } }
                    .accessibilityLabel("Read saved captions for \(video.title)")
                    .fixedSize()
            } else {
                Button("Save captions…") {
                    state.addVideoURL = video.url.absoluteString
                    state.showAddSheet = true
                }
                .accessibilityLabel("Save captions for \(video.title)")
                .fixedSize()
            }
        }
        .padding(.vertical, Theme.Metrics.compact)
    }

    private var channelControls: some View {
        VStack(alignment: .leading, spacing: Theme.Metrics.compact) {
            Text("Follow a channel").font(.headline).accessibilityAddTraits(.isHeader)
            Text("On a YouTube channel, use Share channel → Copy channel ID, or paste its /channel/ link.")
                .font(.callout)
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                TextField("YouTube channel ID or link", text: $input, prompt: Text("Paste a channel ID or /channel/ link"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .focused($editingChannel)
                    .onSubmit(addChannel)
                    .accessibilityLabel("YouTube channel ID or link")
                Button("Follow", action: addChannel)
                    .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Button("Import a channel list…") {
                formError = nil
                choosingFile = true
            }
            Text("Accepts a JSON list of up to \(PublicChannelFeed.maximumChannels) channel IDs. No Google credentials are needed.")
                .font(.caption).foregroundStyle(Theme.muted)
            if let formError {
                Label(formError, systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.updatesFrequently)
            }
            ForEach(channels, id: \.self) { id in
                let name = feeds.first(where: { $0.id == id })?.title ?? id
                HStack {
                    Text(name).lineLimit(2)
                    if failedIDs.contains(id) {
                        Text("Feed unavailable").foregroundStyle(Theme.muted).font(.caption)
                    }
                    Spacer()
                    Button("Unfollow") {
                        storedChannels = channels.filter { $0 != id }.joined(separator: ",")
                        formError = nil
                    }
                    .accessibilityLabel("Unfollow \(name)")
                }
            }
        }
        .padding(Theme.Metrics.group)
        .background(Theme.ink.opacity(0.035), in: RoundedRectangle(cornerRadius: 9))
        .hairlineBorder(radius: 9)
    }

    private func message(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout.weight(.semibold))
            Text(detail).font(.callout).foregroundStyle(Theme.muted)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 5)
    }

    private func addChannel() {
        guard let id = PublicChannelFeed.channelID(input) else {
            formError = InboxFeedError.invalidChannel.errorDescription
            editingChannel = true
            return
        }
        if follow([id]) { input = "" }
    }

    @discardableResult
    private func follow(_ ids: [String]) -> Bool {
        let additions = ids.filter { !channels.contains($0) }
        guard !additions.isEmpty else {
            formError = "You’re already following those channels."
            return false
        }
        guard channels.count + additions.count <= PublicChannelFeed.maximumChannels else {
            formError = "You can follow up to \(PublicChannelFeed.maximumChannels) channels in this preview. Unfollow a channel first."
            return false
        }
        formError = nil
        managing = true
        storedChannels = (channels + additions).joined(separator: ",")
        return true
    }

    private func loadChannels(_ ids: [String]) async {
        feeds.removeAll { !ids.contains($0.id) }
        failedIDs = []
        isLoading = !ids.isEmpty
        await withTaskGroup(of: (String, PublicChannelFeed?).self) { group in
            for id in ids {
                group.addTask { (id, try? await PublicChannelFeed.fetch(id)) }
            }
            for await (id, feed) in group {
                guard !Task.isCancelled else { continue }
                if let feed {
                    feeds.removeAll { $0.id == id }
                    feeds.append(feed)
                } else {
                    failedIDs.insert(id)
                }
            }
        }
        if !Task.isCancelled { isLoading = false }
    }
}
