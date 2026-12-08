import SwiftUI
import YtmdIntegration

/// Mentions the CLI and skill once, as a dismissible banner, and only after
/// the app has done its job at least once (a brief exists). Never a modal: a
/// new user's first minutes are the digest. Shown only when a coding agent is
/// installed, the app carries the CLI, and either no ytmd is on PATH or no
/// agent has the skill. Its button opens the setup sheet.
struct SetupGate: ViewModifier {
    @Environment(AppState.self) private var state
    @AppStorage("cliSetupOffered") private var offered = false

    func body(content: Content) -> some View {
        content
            .task(id: state.briefIDs.isEmpty) {
                guard !offered, !state.briefIDs.isEmpty else { return }
                // Runs the one-time Python check off the main thread, so the
                // first CLI lookup in a view never waits on it.
                let needed = await Task.detached(priority: .utility) {
                    _ = BundledCLI.systemPythonSupported
                    return !BundledCLI.detectedAgents(home: SetupCLI.home).isEmpty && BundledCLI.setupNeeded(home: SetupCLI.home)
                }.value
                // Never replace a message the person hasn't read; try next launch.
                guard !offered, needed, state.banner == nil else { return }
                offered = true
                state.banner = Banner(
                    kind: .info,
                    title: "Let your coding agent read your library",
                    message: "Optional. Adds the ytmd command for Pi, Claude Code, or Codex.",
                    action: .setUpAgents
                )
            }
    }
}

extension View {
    func setupGate() -> some View { modifier(SetupGate()) }
}
