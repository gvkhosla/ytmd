import SwiftUI
import YtmdIntegration

/// The video page's right column: the brief's moments, Ask, then the
/// transcript following the playhead.
struct PlayerSidebar: View {
    @Environment(AppState.self) private var state
    let payload: TranscriptPayload
    var stacked = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Metrics.group) {
            // Stacked, the brief right above already lists the moments.
            if !stacked, let brief = state.brief(for: payload.video.id), !brief.points.isEmpty {
                PlayerMoments(points: brief.points, videoID: payload.video.id)
            }
            AskPanel(payload: payload, maxHistoryHeight: stacked ? Theme.Player.stackedTranscriptHeight : Theme.Player.askHistoryHeight)
                .id("ask")
            VStack(alignment: .leading, spacing: Theme.Metrics.compact) {
                Text("Transcript").sectionLabelStyle()
                PlayerTranscript(payload: payload)
                    .frame(maxHeight: stacked ? Theme.Player.stackedTranscriptHeight : .infinity)
            }
        }
    }
}

/// The moments as a compact list. The one containing the playhead is marked.
struct PlayerMoments: View {
    @Environment(AppState.self) private var state
    let points: [Brief.Point]
    let videoID: String

    private var currentIndex: Int? {
        guard state.playerVideoID == videoID, state.playhead > 0 else { return nil }
        return points.lastIndex { $0.seconds <= state.playhead + 0.5 }
    }

    var body: some View {
        let current = currentIndex
        VStack(alignment: .leading, spacing: 0) {
            Text("Moments").sectionLabelStyle().padding(.bottom, 6)
            ForEach(Array(points.enumerated()), id: \.element.id) { index, point in
                if index > 0 { Divider().padding(.leading, Theme.Player.timeColumn) }
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    PlayerTimestamp(seconds: point.seconds, videoID: videoID, isCurrent: index == current)
                        .frame(width: Theme.Player.timeColumn, alignment: .leading)
                    Text(point.title)
                        .font(Theme.Fonts.callout.weight(index == current ? .semibold : .regular))
                        .foregroundStyle(index == current ? Theme.ink : Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 7)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(index == current ? .isSelected : [])
            }
        }
    }
}

/// A compact transcript that scrolls to the passage being spoken. Scrolling
/// it yourself pauses that for a few seconds.
struct PlayerTranscript: View {
    @Environment(AppState.self) private var state
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let payload: TranscriptPayload

    @State private var userScrolledAt = Date.distantPast

    private var currentPassage: Int? {
        guard state.playerVideoID == payload.video.id, state.playhead > 0 else { return nil }
        return payload.passages.last { $0.start <= state.playhead + 0.001 }?.passageIndex
    }

    var body: some View {
        let current = currentPassage
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(payload.passages) { passage in
                        PlayerPassage(passage: passage, videoID: payload.video.id, isCurrent: passage.passageIndex == current)
                            .id(passage.passageIndex)
                    }
                }
            }
            .scrollIndicators(.automatic)
            .onScrollWheel { userScrolledAt = Date() }
            .onChange(of: current) { _, value in
                guard let value, Date().timeIntervalSince(userScrolledAt) > Theme.Player.followPause else { return }
                withAnimation(Theme.motion(reduceMotion)) { proxy.scrollTo(value, anchor: .top) }
            }
        }
        .accessibilityLabel("Transcript, following the video")
    }
}

private struct PlayerPassage: View {
    let passage: Passage
    let videoID: String
    let isCurrent: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            PlayerTimestamp(seconds: passage.start, videoID: videoID, isCurrent: isCurrent)
                .frame(width: Theme.Player.timeColumn, alignment: .leading)
            Text(passage.text)
                .font(Theme.Fonts.callout)
                .lineSpacing(3)
                .foregroundStyle(isCurrent ? Theme.ink : Theme.muted)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}
