import SwiftUI
import YtmdIntegration

/// The in-app player: 16:9, rounded, and wired to the app's playhead. Falls
/// back to the thumbnail and a link out when the embed can't play here.
struct PlayerView: View {
    @Environment(AppState.self) private var state
    @Environment(\.openURL) private var openURL
    let videoID: String

    @State private var failed = false

    var body: some View {
        Color.black
            .aspectRatio(Theme.Player.aspectRatio, contentMode: .fit)
            .overlay {
                if failed || EvidenceLink(videoID: videoID) == nil {
                    fallback
                } else {
                    PlayerWebView(videoID: videoID, start: { resumeAt }, command: state.playerCommand) { event in
                        receive(event)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.Metrics.cardRadius, style: .continuous))
            .onAppear { state.attachPlayer(videoID) }
            .onDisappear { state.detachPlayer() }
            #if DEBUG
            .task(id: videoID) {
                // `-qa.seek SECONDS` seeks once the player is up and logs the
                // playhead a few seconds later, to check the bridge end to end.
                let seconds = UserDefaults.standard.double(forKey: "qa.seek")
                guard seconds > 0 else { return }
                state.seek(to: seconds)
                try? await Task.sleep(for: .seconds(4))
                FileHandle.standardError.write(Data("qa.playhead \(state.playhead) playing \(state.isPlaying)\n".utf8))
            }
            #endif
    }

    /// Returning to a page resumes from the playhead it left.
    private var resumeAt: Double { state.playerVideoID == videoID ? state.playhead : 0 }

    private func receive(_ event: PlayerWebView.Event) {
        switch event {
        case .ready:
            break
        case let .time(seconds, playing):
            guard state.playerVideoID == videoID else { return }
            if abs(state.playhead - seconds) > 0.05 { state.playhead = seconds }
            if state.isPlaying != playing { state.isPlaying = playing }
        case .failed:
            failed = true
        case let .applied(id):
            if state.playerCommand?.id == id { state.playerCommand = nil }
        }
    }

    private var fallback: some View {
        Button {
            if let url = PlayerTimestamp.youtubeURL(videoID, at: state.playhead) { openURL(url) }
        } label: {
            Thumbnail(id: videoID, radius: 0)
                .overlay { Color.black.opacity(0.45) }
                .overlay {
                    Label("Watch on YouTube", systemImage: "arrow.up.right")
                        .font(Theme.Fonts.headline)
                        .foregroundStyle(.white)
                }
        }
        .buttonStyle(.plain)
        .help("This video can’t play here. Open it on YouTube.")
        .accessibilityLabel("Watch on YouTube")
    }
}
