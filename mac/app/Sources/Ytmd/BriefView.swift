import SwiftUI
import YtmdIntegration

/// The brief under the player: the verdict, the one-line gist, the argument,
/// where to start, and the moments, each one a seek into the video.
struct BriefView: View {
    @Environment(AppState.self) private var state
    let video: VideoInfo

    var body: some View {
        if let brief = state.brief(for: video.id) {
            BriefContent(brief: brief, video: video)
        } else if state.isQueued(video.id) {
            BriefStatusLine(text: "Queued behind \(state.writingBriefs.count) other brief\(state.writingBriefs.count == 1 ? "" : "s").", action: "Cancel") {
                state.cancelBrief(for: video.id)
            }
        } else if let started = state.writingBriefs[video.id] {
            BriefProgress(started: started, agent: state.resolvedBriefWriter?.label ?? "Your agent") {
                state.cancelBrief(for: video.id)
            }
        } else {
            BriefPrompt(video: video, error: state.briefErrors[video.id])
        }
    }
}

private struct BriefContent: View {
    @Environment(AppState.self) private var state
    let brief: Brief
    let video: VideoInfo

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Metrics.wide) {
            VStack(alignment: .leading, spacing: Theme.Metrics.compact) {
                verdictLine
                if let gist = brief.gist {
                    Text(gist).font(Theme.Fonts.headline).fixedSize(horizontal: false, vertical: true)
                }
                Text(brief.summary)
                    .font(Theme.Fonts.lede)
                    .lineSpacing(6)
                    .fixedSize(horizontal: false, vertical: true)
                if !brief.audience.isEmpty {
                    Text(brief.audience)
                        .font(Theme.Fonts.callout)
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .textSelection(.enabled)

            if let start = brief.startAt { startRow(start) }

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Moments").sectionLabelStyle().id("moments")
                    Spacer()
                    Text("\(brief.verifiedCount) of \(brief.points.count) quotes found in captions")
                        .font(Theme.Fonts.caption)
                        .foregroundStyle(Theme.faint)
                        .help("ytmd checks each quote word for word against the saved captions. It can’t check the agent’s reading of them.")
                }
                .padding(.bottom, 4)
                ForEach(Array(brief.points.enumerated()), id: \.element.id) { index, point in
                    if index > 0 { Divider() }
                    BriefMoment(point: point, videoID: video.id)
                }
            }

            if !brief.caveats.isEmpty || brief.truncatedAt != nil { caveats }

            footer
        }
    }

    @ViewBuilder private var verdictLine: some View {
        let worth = brief.minutes.flatMap { $0 > 0 ? "worth \($0) min" : nil }
        if brief.verdict != nil || worth != nil {
            HStack(spacing: 8) {
                VerdictLabel(verdict: brief.verdict, startAt: brief.verdict == .skim ? brief.startAt : nil)
                if let worth {
                    Text(worth).font(Theme.Fonts.caption).foregroundStyle(Theme.muted)
                }
            }
        }
    }

    private func startRow(_ seconds: Double) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Metrics.compact) {
            Text("Start at").font(Theme.Fonts.callout.weight(.semibold))
            PlayerTimestamp(seconds: seconds, videoID: video.id)
            if !brief.startReason.isEmpty {
                Text(brief.startReason)
                    .font(Theme.Fonts.callout)
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var caveats: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Keep in mind").sectionLabelStyle()
            if let cut = brief.truncatedAt {
                caveat("The brief covers the first \(Format.length(cut)). The transcript was too long to send in full.")
            }
            ForEach(brief.caveats, id: \.self, content: caveat)
        }
    }

    private func caveat(_ text: String) -> some View {
        Text(text)
            .font(Theme.Fonts.callout)
            .foregroundStyle(Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var footer: some View {
        HStack(spacing: 4) {
            Text("Written by \(brief.agent) from the saved captions · \(Format.ago(brief.createdAt)) ·")
            Button("Rewrite") { state.writeBrief(for: video.id) }
                .buttonStyle(.link)
                .disabled(state.isWritingBrief(video.id))
                .help("Write this brief again (⌥⌘B)")
            Spacer(minLength: 0)
        }
        .font(Theme.Fonts.caption)
        .foregroundStyle(Theme.faint)
    }
}

/// One moment in the brief: time, title, what is said, and the checked quote.
private struct BriefMoment: View {
    let point: Brief.Point
    let videoID: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            PlayerTimestamp(seconds: point.seconds, videoID: videoID)
                .frame(width: Theme.Player.timeColumn, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                Text(point.title).font(Theme.Fonts.headline)
                if !point.detail.isEmpty {
                    Text(point.detail).font(Theme.Fonts.body).lineSpacing(4)
                }
                if !point.quote.isEmpty { quote }
            }
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(.vertical, Theme.Metrics.compact)
        .accessibilityElement(children: .contain)
    }

    private var quote: some View {
        HStack(alignment: .top, spacing: 8) {
            Rectangle()
                .fill(point.verified ? Theme.green : Theme.hairline)
                .frame(width: 2)
                .accessibilityHidden(true)
            Text("“\(point.quote)”")
                .font(Theme.Fonts.callout.italic())
                .foregroundStyle(Theme.muted)
            if !point.verified {
                Text("Paraphrased").font(Theme.Fonts.caption).foregroundStyle(Theme.faint)
            }
        }
        .help(point.verified ? "Found word for word in the saved captions" : "Not found in the captions. The agent may have paraphrased.")
        .accessibilityElement(children: .combine)
        .accessibilityHint(point.verified ? "Verified in the captions" : "Not found in the captions")
    }
}
