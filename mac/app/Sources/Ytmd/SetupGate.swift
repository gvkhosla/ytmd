import SwiftUI
import YtmdIntegration

/// Mentions the CLI and skill once, as a dismissible banner, and only after
/// the app has done its job at least once (a brief exists). Never a modal: a
/// new user's first minutes are the digest. Shown only when the app carries
/// the CLI and either no ytmd is on PATH or no agent has the skill. The setup
/// itself lives in Settings → Advanced.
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
                    return BundledCLI.setupNeeded(home: SetupCLI.home)
                }.value
                // Never replace a message the person hasn't read; try next launch.
                guard !offered, needed, state.banner == nil else { return }
                offered = true
                state.banner = Banner(
                    kind: .info,
                    title: "Use ytmd from your coding agent too",
                    message: "Optional. Settings → Advanced → Set up CLI & Skill installs the ytmd command and teaches your agents to read this library."
                )
            }
    }
}

extension View {
    func setupGate() -> some View { modifier(SetupGate()) }
}
