import SwiftUI
import YtmdIntegration

/// Offers the CLI and skill setup once, and only after the app has done its
/// job at least once (a brief exists), so a new user's first minutes are the
/// digest, not a setup sheet. Shown only when the app carries the CLI and
/// either no ytmd is on PATH or no agent has the skill. Always skippable.
struct SetupGate: ViewModifier {
    @Environment(AppState.self) private var state
    @AppStorage("cliSetupOffered") private var offered = false
    @State private var presenting = false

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
                guard !offered, needed else { return }
                offered = true
                presenting = true
            }
            .sheet(isPresented: $presenting) {
                SetupSheet().environment(state)
            }
    }
}

extension View {
    func setupGate() -> some View { modifier(SetupGate()) }
}
