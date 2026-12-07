import SwiftUI
import YtmdIntegration

/// The first thing you see for a saved video: what it argues, where to start,
/// and the moments worth your time, each linked to the second it is said.
struct BriefView: View {
    @Environment(AppState.self) private var state
    let video: VideoInfo

    var body: some View {
        if let brief = state.brief(for: video.id) {
            BriefContent(brief: brief, video: video)
        } else if state.isQueued(video.id) {
            HStack(spacing: 10) {
                Image(systemName: "clock").foregroundStyle(Theme.muted)
                Text("Queued. Your agent is finishing other briefs first.").foregroundStyle(Theme.muted)
                Spacer()
                Button("Cancel") { state.cancelBrief(for: video.id) }.buttonStyle(.link)
            }
        } else if let started = state.writingBriefs[video.id] {
            BriefProgress(started: started, agent: state.resolvedBriefAgent?.label ?? "your agent") {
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
        VStack(alignment: .leading, spacing: 30) {
            VStack(alignment: .leading, spacing: 12) {
                Text(brief.summary)
                    .font(Theme.Fonts.lede)
                    .lineSpacing(5)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if !brief.audience.isEmpty {
                    Text(brief.audience)
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let start = brief.startAt {
                startCard(start)
            }

            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("Key moments").sectionLabelStyle().id("moments")
                    Spacer()
                    Text("\(brief.verifiedCount) of \(brief.points.count) quotes found in captions")
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                        .help("ytmd checks each quote word for word against the saved captions. It can’t check the agent’s interpretation.")
                }
                .padding(.bottom, 8)
                ForEach(brief.points) { point in
                    MomentRow(point: point, videoID: video.id, url: video.url)

                }
            }

            if !brief.caveats.isEmpty || brief.truncatedAt != nil {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Keep in mind").sectionLabelStyle()
                    if let cut = brief.truncatedAt {
                        caveat("The brief covers the first \(Format.length(cut)). The transcript was too long to send in full.")
                    }
                    ForEach(brief.caveats, id: \.self, content: caveat)
                }
            }

            footer
        }
    }

    private func startCard(_ seconds: Double) -> some View {
        Button {
            state.jumpTo(seconds: seconds)
        } label: {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "forward.end.fill")
                    .accessibilityHidden(true)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.onGreen)
                    .frame(width: 30, height: 30)
                    .background(Theme.green, in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text("Only have five minutes? Start at \(Format.timestamp(seconds))")
                        .font(.headline)
                    if !brief.startReason.isEmpty {
                        Text(brief.startReason)
                            .foregroundStyle(Theme.muted)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").foregroundStyle(Theme.faint).padding(.top, 8).accessibilityHidden(true)
            }
            .padding(16)
            .background(Theme.green.opacity(0.07), in: RoundedRectangle(cornerRadius: Theme.Metrics.cardRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Metrics.cardRadius, style: .continuous).strokeBorder(Theme.green.opacity(0.18)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Read the transcript from here")
        .accessibilityHint("Opens the transcript at this point")
    }

    private func caveat(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.circle").foregroundStyle(Theme.muted).font(.caption)
            Text(text).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Text("Written by \(brief.agent) from the saved captions · \(Format.ago(brief.createdAt))")
            Spacer()
            Button("Rewrite") { state.writeBrief(for: video.id) }
                .buttonStyle(.link)
                .disabled(state.isWritingBrief(video.id))
        }
        .font(.caption)
        .foregroundStyle(Theme.faint)
        .padding(.top, 6)
    }
}

private struct MomentRow: View {
    @Environment(AppState.self) private var state
    let point: Brief.Point
    let videoID: String
    let url: String
    @State private var hovering = false

    private var link: String {
        let base = url.contains("?") ? url + "&" : url + "?"
        return base + "t=\(Int(point.seconds))s"
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            TimestampButton(seconds: point.seconds, url: link)
                .frame(width: 62, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                Text(point.title).font(.headline)
                if !point.detail.isEmpty {
                    Text(point.detail)
                        .foregroundStyle(Theme.ink.opacity(0.85))
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !point.quote.isEmpty {
                    HStack(alignment: .top, spacing: 8) {
                        Rectangle()
                            .fill(point.verified ? Theme.green.opacity(0.5) : Theme.hairline)
                            .frame(width: 2)
                        Text("“\(point.quote)”")
                            .font(.system(.callout, design: .serif).italic())
                            .foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                        if !point.verified {
                            Text("Paraphrased").font(.caption2.weight(.medium)).foregroundStyle(Theme.faint)
                        }
                    }
                    .help(point.verified ? "Found word for word in the saved captions" : "Not found in the captions. The agent may have paraphrased.")
                }
            }
            .textSelection(.enabled)
            Spacer(minLength: 0)
            Button {
                state.jumpTo(seconds: point.seconds)
            } label: {
                Image(systemName: "text.alignleft")
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .foregroundStyle(Theme.muted)
            .opacity(hovering ? 1 : 0)
            .help("Read the transcript from here")
            .accessibilityLabel("Read the transcript from \(Format.spoken(point.seconds))")
        }
        .padding(.vertical, 14)
        .padding(.horizontal, 10)
        .background(hovering ? Theme.well : .clear, in: RoundedRectangle(cornerRadius: Theme.Metrics.cardRadius, style: .continuous))
        .padding(.horizontal, -10)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .contain)
    }
}

private struct BriefProgress: View {
    let started: Date
    let agent: String
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            TimelineView(.periodic(from: started, by: 1)) { context in
                let elapsed = Int(context.date.timeIntervalSince(started))
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("\(agent) is reading the captions…").font(.headline)
                    Text("\(elapsed)s").font(.callout.monospacedDigit()).foregroundStyle(Theme.muted)
                    Spacer()
                    Button("Stop", action: cancel).buttonStyle(.link)
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                ForEach([0.92, 0.78, 0.86, 0.55], id: \.self) { width in
                    GeometryReader { proxy in
                        RoundedRectangle(cornerRadius: 4).fill(Theme.well).frame(width: proxy.size.width * width)
                    }
                    .frame(height: 12)
                }
            }
            .accessibilityHidden(true)
            Text("Usually 15–30 seconds. You can keep browsing; it continues in the background.")
                .font(.callout)
                .foregroundStyle(Theme.muted)
        }
        .padding(.vertical, 6)
    }
}

private struct BriefPrompt: View {
    @Environment(AppState.self) private var state
    let video: VideoInfo
    let error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let error {
                Label {
                    Text(error).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: Theme.Metrics.cardRadius, style: .continuous))
            }
            if let agent = state.resolvedBriefAgent {
                Text("Get the gist before you watch").font(.title3.weight(.semibold))
                Text("\(agent.label) reads the saved captions and writes a one-page brief: the argument, where to start, and the key moments with timestamps. ytmd checks every quote against the captions.")
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button {
                        state.writeBrief(for: video.id)
                    } label: {
                        Label(error == nil ? "Write Brief" : "Try Again", systemImage: "sparkles")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    Button("Read Transcript") { state.detailTab = .transcript }.controlSize(.large)
                }
                .padding(.top, 4)
            } else {
                Text("Briefs use the coding agent you already have").font(.title3.weight(.semibold))
                Text("Install Pi, Claude Code, or Codex and ytmd will use it to write briefs from the saved captions. No API key, nothing new to sign in to.")
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Read Transcript") { state.detailTab = .transcript }.controlSize(.large)
            }
        }
    }
}
