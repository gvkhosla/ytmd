import SwiftUI
import YtmdIntegration

/// Offers the CLI and skill setup once, on first run, when the app carries
/// the CLI and either no ytmd is on PATH or no agent has the skill.
struct SetupGate: ViewModifier {
    @Environment(AppState.self) private var state
    @AppStorage("cliSetupOffered") private var offered = false
    @State private var presenting = false

    func body(content: Content) -> some View {
        content
            .task {
                // Runs the one-time Python check off the main thread, so the
                // first CLI lookup in a view never waits on it.
                let needed = await Task.detached(priority: .utility) {
                    _ = BundledCLI.systemPythonSupported
                    return BundledCLI.setupNeeded(home: SetupCLI.home)
                }.value
                guard !offered else { return }
                guard needed else { return }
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
