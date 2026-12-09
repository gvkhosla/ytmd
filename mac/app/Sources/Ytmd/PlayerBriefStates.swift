import SwiftUI
import YtmdIntegration

/// One plain line with one action, for a brief that is waiting.
struct BriefStatusLine: View {
    let text: String
    let action: String
    let perform: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(text).foregroundStyle(Theme.muted)
            Button(action, action: perform).buttonStyle(.link)
            Spacer(minLength: 0)
        }
        .font(Theme.Fonts.callout)
    }
}

/// A brief on its way: the current step with elapsed seconds, and a way to stop.
struct BriefProgress: View {
    let stage: VideoStage
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                StageLabel(stage: stage)
                Button("Stop", action: cancel).buttonStyle(.link).font(Theme.Fonts.callout)
                Spacer(minLength: 0)
            }
            Text("The brief reads the saved captions. It keeps going if you leave this page.")
                .font(Theme.Fonts.callout)
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// No brief yet: one sentence and one button. Errors say what failed, plainly.
struct BriefPrompt: View {
    @Environment(AppState.self) private var state
    let video: VideoInfo
    let error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Metrics.compact) {
            // The no-writer explanation below already says what to do.
            if let error, error != BriefError.noAgent.localizedDescription {
                Text(error)
                    .font(Theme.Fonts.callout)
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Brief failed: \(error)")
            }
            if let error, Self.isSignedOut(error) {
                SettingsLink { Text("Open Settings") }
            } else if let writer = state.resolvedBriefWriter {
                Text(error == nil
                     ? "\(writer.label) can read the saved captions and tell you whether this is worth watching, and where."
                     : "Nothing was saved. You can try again.")
                    .font(Theme.Fonts.callout)
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Button(error == nil ? "Write Brief" : "Try Again") { state.writeBrief(for: video.id) }
                    .buttonStyle(.borderedProminent)
                    .help("Write a brief with \(writer.label) (⌥⌘B)")
            } else {
                Text(BriefError.noAgent.localizedDescription)
                    .font(Theme.Fonts.callout)
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                SettingsLink { Text("Set Up Briefs…") }
            }
        }
    }

    /// A signed-out CLI's message already names the fix; its one button opens Settings.
    private static func isSignedOut(_ error: String) -> Bool {
        SubscriptionService.allCases.contains { BriefError.signedOut($0).localizedDescription == error }
    }
}
