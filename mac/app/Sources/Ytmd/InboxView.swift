import SwiftUI
import YtmdIntegration

/// The daily digest: new uploads from followed channels, grouped by day.
struct InboxView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let items = state.inboxVideos.map { DigestItem(feed: $0, saved: state.savedVideo($0.id)) }
        DigestPage(
            title: "Inbox",
            summary: summary(items),
            sections: Digest.sections(items),
            refreshing: state.isLoadingFeeds,
            onRefresh: { Task { await state.refreshFeeds() } }
        ) {
            if !state.channels.isEmpty, state.resolvedBriefWriter == nil {
                SettingsLink { Text("Set up briefs") }
                    .buttonStyle(.plain)
                    .font(Theme.Fonts.callout.weight(.medium))
                    .foregroundStyle(Theme.muted)
                    .help("Sign in with ChatGPT or Claude so new uploads get a verdict")
            }
        } empty: {
            if state.channels.isEmpty {
                WelcomeInbox()
            } else if state.isLoadingFeeds {
                EmptyView()
            } else if state.allFeedsFailed {
                EmptyPage(
                    message: "Couldn’t reach YouTube. Check your connection.",
                    action: ("Try Again", { Task { await state.refreshFeeds() } })
                )
            } else {
                EmptyPage(message: "You’re caught up. Nothing new in the last seven days.")
            }
        }
    }

    private func summary(_ items: [DigestItem]) -> String? {
        if let worth = Digest.worthSummary(items.map(\.id), brief: state.brief(for:)) { return worth + " this week" }
        guard !state.channels.isEmpty else { return nil }
        let channels = "\(state.channels.count) channel\(state.channels.count == 1 ? "" : "s")"
        let line = items.isEmpty ? "From \(channels)" : "\(items.count) new from \(channels) this week"
        // Say why no verdicts arrive, instead of leaving rows silently unbriefed.
        return state.resolvedBriefWriter == nil ? line + " · Briefs aren’t set up" : line
    }
}

/// First launch: one sentence, one button, and a few channels to follow with
/// one click. Once a channel is followed, the Inbox header says whether
/// briefs are set up.
struct WelcomeInbox: View {
    @Environment(AppState.self) private var state
    @State private var following: String?
    @State private var error: String?

    var body: some View {
        VStack(spacing: Theme.Metrics.group) {
            Text("Follow the channels you learn from, and new uploads arrive here with a brief that says what’s worth your time.")
                .font(Theme.Fonts.body)
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: Theme.Digest.emptyMeasure)
                .fixedSize(horizontal: false, vertical: true)
            Button("Follow a Channel…") { state.showFollowSheet = true }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
            suggestions
            if state.resolvedBriefWriter == nil {
                HStack(spacing: Theme.Metrics.compact / 2) {
                    Text(BriefError.noAgent.localizedDescription)
                    SettingsLink { Text("Open Settings") }
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.ink)
                        .underline()
                        .help("Sign in with ChatGPT or Claude, or use another writer")
                }
                .font(Theme.Fonts.callout)
                .foregroundStyle(Theme.muted)
                .padding(.top, Theme.Metrics.compact)
            }
        }
        .padding(.vertical, Theme.Digest.emptyPadding)
        .frame(maxWidth: .infinity)
    }

    private var suggestions: some View {
        VStack(spacing: Theme.Metrics.compact / 2) {
            HStack(spacing: Theme.Metrics.compact) {
                Text("Or start with").foregroundStyle(Theme.muted)
                ForEach(SuggestedChannel.all) { channel in
                    Button { follow(channel) } label: {
                        HStack(spacing: 4) {
                            Text(channel.name)
                            if following == channel.id { ProgressView().controlSize(.mini) }
                        }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.ink)
                    .fontWeight(.medium)
                    .disabled(following != nil)
                    .help("Follow \(channel.name)")
                    .accessibilityLabel("Follow \(channel.name)")
                }
            }
            if let error {
                Text(error).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(Theme.Fonts.callout)
    }

    private func follow(_ channel: SuggestedChannel) {
        following = channel.id
        error = nil
        Task {
            do {
                try await state.follow(channel.id)
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? "YouTube didn’t return \(channel.name)’s feed. Try again."
            }
            following = nil
        }
    }
}

/// All uploads from one followed channel, in the same rows as the Inbox.
struct ChannelView: View {
    @Environment(AppState.self) private var state
    let channel: String

    var body: some View {
        let items = state.uploads(for: channel).map { DigestItem(feed: $0, saved: state.savedVideo($0.id)) }
        DigestPage(
            title: state.channelName(channel),
            summary: Digest.worthSummary(items.map(\.id), brief: state.brief(for:)) ?? "Latest uploads",
            sections: Digest.sections(items),
            refreshing: state.isLoadingFeeds,
            onRefresh: { Task { await state.refreshFeeds() } }
        ) {
            EmptyView()
        } empty: {
            if state.failedFeeds.contains(channel) {
                EmptyPage(
                    message: "YouTube didn’t return this channel’s public feed.",
                    action: ("Try Again", { Task { await state.refreshFeeds() } })
                )
            }
        }
        .toolbar {
            ToolbarItem {
                Menu {
                    Button("Open on YouTube") {
                        if let url = URL(string: "https://www.youtube.com/channel/\(channel)") { NSWorkspace.shared.open(url) }
                    }
                    Divider()
                    Button("Unfollow", role: .destructive) { state.unfollow(channel) }
                } label: {
                    Label("Channel", systemImage: "ellipsis.circle")
                }
                .help("Channel actions")
            }
        }
    }
}

/// Saved videos, newest saved first. Filtered by the toolbar search.
struct LibraryView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let items = state.videos.map(DigestItem.init(saved:))
            .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        let briefed = state.allVideos.count - state.missingBriefCount
        DigestPage(
            title: "Library",
            summary: "\(state.allVideos.count) saved · \(briefed) with briefs",
            sections: Digest.sections(items)
        ) {
            if state.missingBriefCount > 0, state.resolvedBriefWriter != nil, state.queuedBriefs.isEmpty, state.writingBriefs.isEmpty {
                Button("Brief \(state.missingBriefCount) more") { state.writeMissingBriefs() }
                    .buttonStyle(.plain)
                    .font(Theme.Fonts.callout.weight(.medium))
                    .foregroundStyle(Theme.muted)
                    .help("Write briefs for every saved video that doesn’t have one, three at a time")
            }
        } empty: {
            EmptyPage(
                message: "Nothing saved yet. Save a video from your Inbox, or paste any YouTube link.",
                action: ("Add a Video Link…", { state.showAddSheet = true })
            )
        }
    }
}

/// Empty and error states: one sentence and at most one button, centred.
struct EmptyPage: View {
    let message: String
    var action: (String, () -> Void)?

    var body: some View {
        VStack(spacing: Theme.Metrics.group) {
            Text(message)
                .font(Theme.Fonts.body)
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: Theme.Digest.emptyMeasure)
                .fixedSize(horizontal: false, vertical: true)
            if let action {
                Button(action.0, action: action.1).controlSize(.large)
            }
        }
        .padding(.vertical, Theme.Digest.emptyPadding)
        .frame(maxWidth: .infinity)
    }
}
