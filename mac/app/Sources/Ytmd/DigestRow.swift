import SwiftUI
import YtmdIntegration

/// One video in the digest: verdict and gist first, a small muted thumbnail
/// as a reference mark, and one quiet metadata line.
struct DigestRow: View {
    @Environment(AppState.self) private var state
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let item: DigestItem
    var selected = false
    @State private var hovering = false

    private var brief: Brief? { state.brief(for: item.id) }
    private var saved: Bool { state.isSaved(item.id) }
    private var gist: String? { Digest.gist(brief) }
    private var working: Bool {
        state.savingIDs.contains(item.id) || state.isWritingBrief(item.id) || state.isQueued(item.id)
    }

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Digest.columnSpacing) {
            Thumbnail(id: item.id)
                .frame(width: Theme.Digest.thumbnailWidth, height: Theme.Digest.thumbnailHeight)
                .opacity(hovering || selected ? 1 : Theme.Digest.thumbnailRestingOpacity)
            VStack(alignment: .leading, spacing: Theme.Digest.lineSpacing) {
                if working || brief?.verdict != nil {
                    VerdictLabel(verdict: brief?.verdict, startAt: brief?.startAt, writing: working)
                }
                Text(gist ?? item.title)
                    .font(Theme.Fonts.headline)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                meta
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.vertical, Theme.Digest.rowVerticalPadding)
        .padding(.horizontal, Theme.Digest.rowHorizontalPadding)
        .background(background, in: RoundedRectangle(cornerRadius: Theme.Metrics.controlRadius, style: .continuous))
        .opacity(brief?.verdict == .skip ? Theme.Digest.skipOpacity : 1)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(Theme.motion(reduceMotion), value: hovering)
        .onTapGesture { state.open(item.id) }
        .contextMenu { DigestRowMenu(item: item) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenSummary)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { state.open(item.id) }
        .accessibilityActions {
            if let video = item.feedVideo, !saved, !working {
                Button(saveLabel) { Task { await state.save(video) } }
            }
        }
    }

    private var background: Color {
        if selected { return Theme.ink.opacity(Theme.Digest.selectionOpacity) }
        return hovering ? Theme.well : .clear
    }

    /// "Title · Channel · 1 hr 3 min · worth 13 min" when a gist leads (the
    /// title is already the headline otherwise). Only the title truncates.
    private var meta: some View {
        HStack(spacing: 0) {
            if gist != nil {
                Text(item.title).lineLimit(1).truncationMode(.tail)
                Text("  ·  ").fixedSize()
            }
            Text(metaParts.joined(separator: "  ·  ")).lineLimit(1).fixedSize()
        }
        .font(Theme.Fonts.callout)
        .foregroundStyle(Theme.muted)
        .monospacedDigit()
    }

    private var metaParts: [String] {
        var parts = [item.channel]
        if let duration = item.duration, duration > 0 { parts.append(Format.length(duration)) }
        if let minutes = Digest.worthMinutes(brief) { parts.append("worth \(minutes) min") }
        return parts.filter { !$0.isEmpty }
    }

    /// Unsaved feed videos offer one quiet action on hover.
    @ViewBuilder
    private var trailing: some View {
        if let video = item.feedVideo, !saved, !working, hovering || selected {
            Button(saveLabel) { Task { await state.save(video) } }
                .buttonStyle(.plain)
                .font(Theme.Fonts.callout.weight(.medium))
                .foregroundStyle(Theme.muted)
                .help(state.resolvedBriefWriter == nil
                      ? "Save the captions. Set up briefs in Settings. (⌘S)"
                      : "Save the captions and write a brief (⌘S)")
        }
    }

    /// No brief writer: don't promise a brief.
    private var saveLabel: String { state.resolvedBriefWriter == nil ? "Save" : "Save & Brief" }

    private var spokenSummary: String {
        var parts: [String] = []
        if working { parts.append("Briefing") }
        else if let verdict = brief?.verdict { parts.append(verdict.rawValue.capitalized) }
        parts.append(gist ?? item.title)
        if gist != nil { parts.append(item.title) }
        parts.append(item.channel)
        if let duration = item.duration, duration > 0 { parts.append(Format.spoken(duration)) }
        if let minutes = Digest.worthMinutes(brief) { parts.append("worth \(minutes) minutes") }
        return parts.joined(separator: ". ")
    }
}

/// Right-click actions for a digest row.
struct DigestRowMenu: View {
    @Environment(AppState.self) private var state
    let item: DigestItem

    var body: some View {
        let link = "https://www.youtube.com/watch?v=\(item.id)"
        if state.isSaved(item.id) {
            Button("Open") { state.open(item.id) }
            Button("Read Transcript") { state.open(item.id, tab: .transcript) }
            Button(state.brief(for: item.id) == nil ? "Write Brief" : "Rewrite Brief") { state.writeBrief(for: item.id) }
                .disabled(state.isWritingBrief(item.id))
        } else if let video = item.feedVideo {
            Button(state.resolvedBriefWriter == nil ? "Save" : "Save & Brief") { Task { await state.save(video) } }
                .disabled(state.savingIDs.contains(item.id))
        }
        Button("Open on YouTube") {
            if let url = URL(string: link) { NSWorkspace.shared.open(url) }
        }
        Button("Copy Link") { state.copy(link) }
        if state.isSaved(item.id) {
            Divider()
            Button("Remove from Library…", role: .destructive) { state.pendingRemoval = item.id }
        }
    }
}
