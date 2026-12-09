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
                    let offline = state.failedFeeds.contains(id)
                    row(.channel(id), state.channelName(id), "person.crop.circle",
                        count: state.uploads(for: id).filter { isNew($0) && !state.isSaved($0.id) }.count,
                        badge: offline ? "Offline" : nil)
                        .help(offline ? "Couldn’t reach this channel. ⌘R to try again." : state.channelName(id))
                        .accessibilityValue(offline ? "Couldn’t refresh" : "")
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

    /// `badge` replaces the count, e.g. "Offline" for a channel that couldn't be reached.
    private func row(_ destination: Destination, _ title: String, _ icon: String, count: Int, quiet: Bool = false, badge: String? = nil) -> some View {
        Label {
            Text(title).lineLimit(1)
        } icon: {
            // Monochrome: the accent colour is reserved for time and "verified".
            Image(systemName: icon).foregroundStyle(Theme.muted)
        }
        .badge(badge.map { Text($0).font(Theme.Fonts.caption).foregroundStyle(Theme.muted) }
            ?? (count > 0 ? Text("\(count)").font(Theme.Fonts.caption).monospacedDigit().foregroundStyle(quiet ? Theme.faint : Theme.muted) : nil))
        .tag(destination)
    }

    /// How briefs are set up, then what is running now, if anything. The
    /// activity line carries the app's only spinner.
    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            BriefSetupStatus()
            if let activity {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.mini)
                    Text(activity).font(Theme.Fonts.caption).foregroundStyle(Theme.muted).lineLimit(1)
                    Spacer()
                }
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    /// "Saving 2 · Briefing 3 · 4 queued", else feed checks, else nothing.
    private var activity: String? {
        if let summary = state.activitySummary { return summary }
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
    @State private var followTask: Task<Void, Never>?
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
                Button("Cancel") { followTask?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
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
        followTask = Task {
            do {
                try await state.follow(text)
                dismiss()
            } catch is CancellationError {
                // Cancelled from the sheet: nothing was followed.
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? "That channel couldn’t be found."
            }
            working = false
        }
    }
}
