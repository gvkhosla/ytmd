import SwiftUI

/// Source list in the style of Mail and Podcasts: two places, then the
/// channels you follow. Search lives in the toolbar of the detail column.
struct LibrarySidebar: View {
    @Environment(AppState.self) private var state
    @State private var following = false

    var body: some View {
        List(selection: Binding(
            get: { state.destination },
            set: { if let value = $0 { state.destination = value } }
        )) {
            Section {
                row(.inbox, "Inbox", "tray", count: state.inboxWorthCount)
                row(.library, "Library", "books.vertical", count: state.allVideos.count, quiet: true)
            }
            Section {
                ForEach(state.channels, id: \.self) { id in
                    row(.channel(id), state.channelName(id), "person.crop.circle", count: state.uploads(for: id).filter { isNew($0) && !state.isSaved($0.id) }.count)
                        // Dim while loading and when the last check failed; the help says which.
                        .opacity(state.feeds[id] == nil || state.failedFeeds.contains(id) ? 0.5 : 1)
                        .help(state.failedFeeds.contains(id) ? "Couldn’t refresh this channel" : state.channelName(id))
                        .contextMenu {
                            Button("Open on YouTube") {
                                if let url = URL(string: "https://www.youtube.com/channel/\(id)") { NSWorkspace.shared.open(url) }
                            }
                            Divider()
                            Button("Unfollow", role: .destructive) { state.unfollow(id) }
                        }
                }
                Button {
                    following = true
                } label: {
                    Label { Text("Follow a Channel…") } icon: { Image(systemName: "plus").foregroundStyle(Theme.muted) }
                        .foregroundStyle(Theme.muted)
                }
                .buttonStyle(.plain)
                .help("Follow a channel by @handle or link (⇧⌘N)")
                .disabled(state.channels.count >= PublicChannelFeed.maximumChannels)
            } header: {
                Text("Channels")
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        .sheet(isPresented: $following) { FollowChannelSheet().environment(state) }
    }

    private func isNew(_ video: InboxVideo) -> Bool {
        video.published > Date().addingTimeInterval(-7 * 86_400)
    }

    private func row(_ destination: Destination, _ title: String, _ icon: String, count: Int, quiet: Bool = false) -> some View {
        Label {
            Text(title).lineLimit(1)
        } icon: {
            // Monochrome: the accent colour is reserved for time and "verified".
            Image(systemName: icon).foregroundStyle(Theme.muted)
        }
        .badge(count > 0 ? Text("\(count)").font(Theme.Fonts.caption).monospacedDigit().foregroundStyle(quiet ? Theme.faint : Theme.muted) : nil)
        .tag(destination)
    }

    /// What is running now, if anything, above how briefs are set up.
    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let activity {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.mini)
                    Text(activity).font(Theme.Fonts.caption).foregroundStyle(Theme.muted).lineLimit(1)
                    Spacer()
                }
                .transition(.opacity)
            }
            BriefSetupStatus()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var activity: String? {
        let briefs = state.writingBriefs.count
        let saving = state.savingIDs.count
        if saving > 0 { return "Saving captions…" }
        let queued = state.queuedBriefs.count
        if briefs > 0 { return (briefs == 1 ? "Writing a brief" : "Writing \(briefs) briefs") + (queued > 0 ? ", \(queued) queued…" : "…") }
        if state.isLoadingFeeds { return "Checking channels…" }
        return nil
    }
}

/// Accepts what people actually copy: an @handle, a channel link, or a
/// link to any of the channel's videos.
struct FollowChannelSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var error: String?
    @State private var working = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Metrics.group) {
            VStack(alignment: .leading, spacing: Theme.Digest.lineSpacing) {
                Text("Follow a channel").font(Theme.Fonts.title)
                Text(state.resolvedBriefWriter == nil
                     ? "New uploads arrive in your Inbox. No sign-in."
                     : "New uploads arrive in your Inbox with a brief. No sign-in.")
                    .font(Theme.Fonts.callout)
                    .foregroundStyle(Theme.muted)
            }
            TextField("@handle, channel link, or a video link", text: $input)
                .textFieldStyle(.roundedBorder)
                .font(Theme.Fonts.body)
                .controlSize(.large)
                .focused($focused)
                .onSubmit(submit)
                .disabled(working)
            if let error {
                Text(error)
                    .foregroundStyle(Theme.muted)
                    .font(Theme.Fonts.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(action: submit) {
                    if working { ProgressView().controlSize(.small).frame(width: Theme.Digest.sheetButtonWidth) } else { Text("Follow").frame(width: Theme.Digest.sheetButtonWidth) }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty || working)
            }
        }
        .font(Theme.Fonts.callout)
        .padding(Theme.Metrics.wide)
        .frame(width: Theme.Digest.sheetWidth)
        .onAppear { focused = true }
    }

    private func submit() {
        let text = input
        working = true
        error = nil
        Task {
            do {
                try await state.follow(text)
                dismiss()
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? "That channel couldn’t be found."
            }
            working = false
        }
    }
}
