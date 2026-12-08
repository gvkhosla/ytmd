import SwiftUI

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
            EmptyView()
        } empty: {
            if state.channels.isEmpty {
                EmptyPage(
                    message: "Follow the channels you learn from, and new uploads arrive here with a brief that says what’s worth your time.",
                    action: ("Follow a Channel…", { state.showFollowSheet = true })
                )
            } else if !state.isLoadingFeeds {
                EmptyPage(message: "You’re caught up. Nothing new in the last seven days.")
            }
        }
    }

    private func summary(_ items: [DigestItem]) -> String? {
        if let worth = Digest.worthSummary(items.map(\.id), brief: state.brief(for:)) { return worth + " this week" }
        guard !state.channels.isEmpty else { return nil }
        let channels = "\(state.channels.count) channel\(state.channels.count == 1 ? "" : "s")"
        return items.isEmpty ? "From \(channels)" : "\(items.count) new from \(channels) this week"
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
                    .help("Write briefs for every saved video that doesn’t have one, two at a time")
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
