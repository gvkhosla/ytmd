import SwiftUI
import YtmdIntegration

/// The brief under the player: the verdict, the one-line gist, the argument,
/// where to start, and the moments, each one a seek into the video.
struct BriefView: View {
    @Environment(AppState.self) private var state
    let video: VideoInfo

    var body: some View {
        if let brief = state.brief(for: video.id) {
            VStack(alignment: .leading, spacing: Theme.Metrics.group) {
                if state.isQueued(video.id) || state.isWritingBrief(video.id) {
                    rewriteStatus
                    Divider()
                }
                BriefContent(brief: brief, video: video)
            }
        } else if state.isQueued(video.id) {
            BriefStatusLine(text: "Queued behind \(state.writingBriefs.count) other brief\(state.writingBriefs.count == 1 ? "" : "s").", action: "Cancel") {
                state.cancelBrief(for: video.id)
            }
        } else if let started = state.writingBriefs[video.id] {
            BriefProgress(started: started, agent: state.resolvedBriefWriter?.label ?? "Your agent", style: state.pendingStyle(for: video.id)) {
                state.cancelBrief(for: video.id)
            }
        } else {
            BriefPrompt(video: video, error: state.briefErrors[video.id])
        }
    }

    /// A rewrite in progress over the brief it will replace.
    @ViewBuilder private var rewriteStatus: some View {
        if let started = state.writingBriefs[video.id] {
            BriefProgress(started: started, agent: state.resolvedBriefWriter?.label ?? "Your agent", style: state.pendingStyle(for: video.id), rewriting: true) {
                state.cancelBrief(for: video.id)
            }
        } else {
            BriefStatusLine(text: "Rewrite queued as \(state.pendingStyle(for: video.id).preset.name).", action: "Cancel") {
                state.cancelBrief(for: video.id)
            }
        }
    }
}

/// Changes the default style from the video page. New briefs use it; this
/// brief changes only when you rewrite it.
struct BriefStyleMenu: View {
    @Environment(AppState.self) private var state
    @State private var editingCareAbout = false

    var body: some View {
        @Bindable var state = state
        Menu {
            Picker("Style", selection: $state.briefStyle.preset) {
                ForEach(BriefStyle.Preset.allCases) { preset in
                    Text(preset.name).tag(preset)
                }
            }
            .pickerStyle(.inline)
            Picker("Length", selection: $state.briefStyle.length) {
                ForEach(BriefStyle.Length.allCases) { Text($0.name).tag($0) }
            }
            Divider()
            Button("Edit What I Care About…") { editingCareAbout = true }
        } label: {
            Text("Style: \(state.briefStyle.preset.name)")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .font(Theme.Fonts.callout)
        .foregroundStyle(Theme.muted)
        .help("The style for new briefs. Existing briefs keep theirs until rewritten.")
        .accessibilityLabel("Brief style: \(state.briefStyle.preset.name)")
        .sheet(isPresented: $editingCareAbout) { CareAboutSheet().environment(state) }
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

    /// Verdict and worth on the left; the style and a rewrite on the right.
    private var verdictLine: some View {
        let worth = brief.minutes.flatMap { $0 > 0 ? "worth \($0) min" : nil }
        return HStack(spacing: 8) {
            if brief.verdict != nil || worth != nil {
                VerdictLabel(verdict: brief.verdict, startAt: brief.verdict == .skim ? brief.startAt : nil)
                if let worth {
                    Text(worth).font(Theme.Fonts.caption).foregroundStyle(Theme.muted)
                }
            }
            Spacer(minLength: Theme.Metrics.compact)
            BriefStyleMenu()
            Button(rewriteLabel) { state.writeBrief(for: video.id) }
                .buttonStyle(.link)
                .font(Theme.Fonts.callout)
                .disabled(busy || state.resolvedBriefWriter == nil)
                .help(state.resolvedBriefWriter == nil ? "Set up briefs in Settings first" : "Write this brief again as \(state.briefStyle.label) (⌥⌘B)")
        }
    }

    private var busy: Bool { state.isWritingBrief(video.id) || state.isQueued(video.id) }

    /// "Rewrite as Deep notes" when the chosen style differs from this brief's.
    private var rewriteLabel: String {
        (brief.style ?? .default) == state.briefStyle ? "Rewrite Brief" : "Rewrite as \(state.briefStyle.preset.name)"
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

    /// "Deep notes · " for briefs that recorded a style.
    private var styleNote: String { brief.style.map { $0.label + " · " } ?? "" }

    private var footer: some View {
        HStack(spacing: 4) {
            Text("Written by \(brief.agent) from the saved captions · \(styleNote)\(Format.ago(brief.createdAt))")
                .help(brief.style.map { $0.careAbout.isEmpty ? $0.label : "\($0.label). What you care about: \($0.careAbout)" } ?? "Written before brief styles")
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
