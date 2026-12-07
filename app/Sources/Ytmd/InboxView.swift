import SwiftUI

/// Everything a card needs, whether the video is saved or only in a feed.
struct CardItem: Identifiable, Equatable {
    let id: String
    let title: String
    let channel: String
    let duration: Double?
    let date: Date?
    let feedVideo: InboxVideo?
}

/// New uploads from followed channels, newest first.
struct InboxView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let items = state.inboxVideos.map(card)
        CardGridPage(
            title: "Inbox",
            subtitle: state.channels.isEmpty ? nil : "Last 7 days from \(state.channels.count) channel\(state.channels.count == 1 ? "" : "s")",
            items: items,
            refreshing: state.isLoadingFeeds,
            onRefresh: { Task { await state.refreshFeeds() } }
        ) {
            if state.channels.isEmpty {
                EmptyPage(
                    icon: "tray",
                    title: "Follow the channels you learn from",
                    message: "New uploads land here. Save one and your coding agent writes a brief with timestamps, so you know what’s worth watching.",
                    primary: ("Follow a Channel…", { state.showFollowSheet = true }),
                    secondary: ("Add a Video Link…", { state.showAddSheet = true })
                )
            } else if !state.isLoadingFeeds {
                EmptyPage(icon: "checkmark.circle", title: "You’re caught up", message: "Nothing new in the last seven days. Older uploads are under each channel.")
            }
        }
    }

    private func card(_ video: InboxVideo) -> CardItem {
        CardItem(id: video.id, title: video.title, channel: video.channel, duration: state.savedVideo(video.id)?.durationS, date: video.published, feedVideo: video)
    }
}

/// All uploads from one followed channel.
struct ChannelView: View {
    @Environment(AppState.self) private var state
    let channel: String

    var body: some View {
        let items = state.uploads(for: channel).map {
            CardItem(id: $0.id, title: $0.title, channel: $0.channel, duration: state.savedVideo($0.id)?.durationS, date: $0.published, feedVideo: $0)
        }
        CardGridPage(
            title: state.channelName(channel),
            subtitle: "Latest uploads",
            items: items,
            refreshing: state.isLoadingFeeds,
            onRefresh: { Task { await state.refreshFeeds() } }
        ) {
            if state.failedFeeds.contains(channel) {
                EmptyPage(icon: "wifi.exclamationmark", title: "Couldn’t reach this channel", message: "YouTube didn’t return its public feed. Try again in a moment.")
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
            }
        }
    }
}

/// Saved videos. Filtered as you type in the toolbar search field.
struct LibraryView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let items = state.videos.map {
            CardItem(id: $0.id, title: $0.title, channel: $0.channel, duration: $0.durationS, date: nil, feedVideo: nil)
        }
        CardGridPage(
            title: "Library",
            subtitle: "\(state.allVideos.count) saved · \(state.allVideos.count - state.missingBriefCount) with briefs",
            items: items,
            accessory: state.missingBriefCount > 0 && state.resolvedBriefAgent != nil && state.queuedBriefs.isEmpty && state.writingBriefs.isEmpty
                ? AnyView(Button {
                    state.writeMissingBriefs()
                } label: {
                    Label("Brief \(state.missingBriefCount) more", systemImage: "sparkles")
                }
                .help("Write briefs for every saved video that doesn’t have one, two at a time"))
                : nil
        ) {
            EmptyPage(
                icon: "books.vertical",
                title: "Nothing saved yet",
                message: "Save a video from your Inbox, or paste any YouTube link. Captions are kept on this Mac and searchable offline.",
                primary: ("Add a Video Link…", { state.showAddSheet = true })
            )
        }
    }
}

/// Shared page chrome: large title, adaptive grid of cards, and an empty
/// state when there is nothing to show.
struct CardGridPage<Empty: View>: View {
    @Environment(AppState.self) private var state
    let title: String
    var subtitle: String?
    let items: [CardItem]
    var refreshing = false
    var onRefresh: (() -> Void)?
    var accessory: AnyView?
    @ViewBuilder var empty: Empty

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(Theme.Fonts.pageTitle).lineLimit(1)
                        if let subtitle { Text(subtitle).foregroundStyle(Theme.muted) }
                    }
                    Spacer()
                    if let accessory { accessory }
                    if let onRefresh {
                        Button(action: onRefresh) {
                            Image(systemName: "arrow.clockwise")
                                .rotationEffect(.degrees(refreshing ? 360 : 0))
                                .animation(refreshing ? .linear(duration: 1).repeatForever(autoreverses: false) : .default, value: refreshing)
                        }
                        .buttonStyle(.borderless)
                        .disabled(refreshing)
                        .help("Check for new uploads")
                        .accessibilityLabel("Check for new uploads")
                    }
                }
                if items.isEmpty {
                    empty.frame(maxWidth: .infinity)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: Theme.Metrics.gridMin), spacing: 22, alignment: .top)], alignment: .leading, spacing: 28) {
                        ForEach(items) { item in VideoCard(item: item) }
                    }
                }
            }
            .padding(.horizontal, Theme.Metrics.wide)
            .padding(.top, 18)
            .padding(.bottom, Theme.Metrics.section)
        }
    }
}

/// One video: thumbnail, title, and a single status line that says what you
/// can do next. Clicking opens it; saving never needs a form.
struct VideoCard: View {
    @Environment(AppState.self) private var state
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let item: CardItem
    @State private var hovering = false

    private var saved: Bool { state.isSaved(item.id) }

    var body: some View {
        Button {
            if saved { state.open(item.id) }
            else if let video = item.feedVideo { Task { await state.save(video) } }
        } label: {
            VStack(alignment: .leading, spacing: 9) {
                Thumbnail(id: item.id, duration: item.duration)
                    .overlay {
                        if !saved {
                            ZStack {
                                Color.black.opacity(hovering ? 0.38 : 0)
                                if hovering || state.savingIDs.contains(item.id) {
                                    saveBadge
                                }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: Theme.Metrics.controlRadius, style: .continuous))
                        }
                    }
                    .scaleEffect(hovering && !reduceMotion ? 1.015 : 1)
                    .shadow(color: .black.opacity(hovering ? 0.16 : 0), radius: 10, y: 4)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 5) {
                        Text(item.channel).lineLimit(1)
                        if let date = item.date {
                            Text("·")
                            Text(Format.ago(date)).fixedSize()
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
                    status.padding(.top, 2)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Theme.motion(reduceMotion), value: hovering)
        .contextMenu { menu }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.title + ", " + item.channel)
        .accessibilityHint(saved ? "Opens the video" : "Saves captions and writes a brief")
    }

    private var saveBadge: some View {
        HStack(spacing: 6) {
            if state.savingIDs.contains(item.id) {
                ProgressView().controlSize(.small).tint(.white)
                Text("Saving…")
            } else {
                Image(systemName: "sparkles")
                Text("Save & Brief")
            }
        }
        .font(.callout.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(.ultraThinMaterial.opacity(0.9), in: Capsule())
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private var status: some View {
        if state.isWritingBrief(item.id) {
            StatusLine(icon: "sparkles", text: "Writing brief…", tint: Theme.green, busy: true)
        } else if state.isQueued(item.id) {
            StatusLine(icon: "clock", text: "Brief queued", tint: Theme.muted)
        } else if state.brief(for: item.id) != nil {
            StatusLine(icon: "text.quote", text: "Brief ready", tint: Theme.green)
        } else if state.savingIDs.contains(item.id) {
            StatusLine(icon: "arrow.down.circle", text: "Saving captions…", tint: Theme.muted, busy: true)
        } else if saved {
            StatusLine(icon: "checkmark.circle", text: "Saved", tint: Theme.muted)
        }
    }

    @ViewBuilder
    private var menu: some View {
        if saved {
            Button("Open") { state.open(item.id) }
            Button("Read Transcript") { state.open(item.id, tab: .transcript) }
            Button(state.brief(for: item.id) == nil ? "Write Brief" : "Rewrite Brief") { state.writeBrief(for: item.id) }
                .disabled(state.isWritingBrief(item.id))
        } else if let video = item.feedVideo {
            Button("Save & Brief") { Task { await state.save(video) } }
        }
        Button("Open on YouTube") {
            if let url = URL(string: "https://www.youtube.com/watch?v=\(item.id)") { NSWorkspace.shared.open(url) }
        }
        Button("Copy Link") { state.copy("https://www.youtube.com/watch?v=\(item.id)") }
        if saved {
            Divider()
            Button("Remove from Library…", role: .destructive) { state.pendingRemoval = item.id }
        }
    }
}

struct StatusLine: View {
    let icon: String
    let text: String
    let tint: Color
    var busy = false

    var body: some View {
        HStack(spacing: 5) {
            if busy {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: icon).font(.system(size: 10, weight: .semibold)).accessibilityHidden(true)
            }
            Text(text)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(tint)
    }
}

/// A calm, centred empty state with at most two actions.
struct EmptyPage: View {
    let icon: String
    let title: String
    let message: String
    var primary: (String, () -> Void)?
    var secondary: (String, () -> Void)?

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: icon)
                .accessibilityHidden(true)
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(Theme.faint)
                .padding(.bottom, 4)
            Text(title).font(.title3.weight(.semibold))
            Text(message)
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 400)
                .fixedSize(horizontal: false, vertical: true)
            if primary != nil || secondary != nil {
                HStack(spacing: 10) {
                    if let secondary { Button(secondary.0, action: secondary.1).controlSize(.large) }
                    if let primary { Button(primary.0, action: primary.1).buttonStyle(.borderedProminent).controlSize(.large) }
                }
                .padding(.top, 6)
            }
        }
        .padding(.vertical, 70)
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity)
    }
}
