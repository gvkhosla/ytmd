import SwiftUI
import YtmdIntegration

/// Settings → Advanced: which ytmd CLI the app uses, whether agents have the
/// skill, and the setup sheet that installs both.
struct AgentSetupSettings: View {
    @Environment(AppState.self) private var state
    @State private var showingSetup = false

    var body: some View {
        Group {
            LabeledContent("ytmd CLI") {
                HStack(spacing: Theme.Metrics.compact / 2) {
                    VStack(alignment: .trailing) {
                        Text(state.cliExecutable ?? "Not found")
                            .font(.callout)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        Text(source).font(Theme.Fonts.caption).foregroundStyle(Theme.muted)
                    }
                    Button("Choose…") { state.chooseCLIExecutable() }
                    if !state.cliPath.isEmpty {
                        Button("Auto-detect") { state.cliPath = "" }
                    }
                }
            }
            if let diagnostics = state.cliDiagnostics { details(diagnostics) }
            if let problem = state.cliProblem {
                note(problem).foregroundStyle(Theme.ink).textSelection(.enabled)
            }
            ForEach(state.installedSkills) { skill in
                LabeledContent(skill.path.contains("/.claude/") ? "Claude Code skill" : "Pi / Codex skill") {
                    Text(skill.label).font(Theme.Fonts.callout).foregroundStyle(skill.matches ? Theme.ink : Theme.muted)
                }
            }
            HStack {
                Button("Set up CLI & Skill…") { showingSetup = true }
                    .disabled(CLIIntegration.bundledCLI == nil)
                    .help(CLIIntegration.bundledCLI == nil ? "This build does not include the CLI" : "Install ytmd in ~/.local/bin and add the skill to your agents")
                Button(state.isCheckingCLI ? "Checking…" : "Check Again") { Task { await state.checkAgentIntegration() } }
                    .disabled(state.isCheckingCLI)
            }
            note("Optional. The CLI and skill let your coding agent read your library; the app works without them.")
        }
        .font(Theme.Fonts.callout)
        .sheet(isPresented: $showingSetup) { SetupSheet().environment(state) }
    }

    private var source: String {
        guard let path = state.cliExecutable else { return "Set it up below, or choose one" }
        if BundledCLI.isBundled(path) { return "Bundled with the app, not on your PATH" }
        return state.cliPath.isEmpty ? "Installed on PATH" : "Chosen"
    }

    @ViewBuilder
    private func details(_ diagnostics: CLIDiagnostics) -> some View {
        LabeledContent("CLI version") {
            Text(diagnostics.version).font(Theme.Fonts.callout).monospacedDigit().foregroundStyle(Theme.muted)
        }
        if !CLIIntegration.sameLibrary(diagnostics.library, state.activeLibrary) {
            note("The CLI default library is \(diagnostics.library). Copied agent requests set YTMD_DIR to \(state.activeLibrary), so both read the same videos.")
        }
        if !diagnostics.supportsSkillInstall {
            note("Skill setup needs ytmd 0.7 or newer.")
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(Theme.Fonts.caption)
            .foregroundStyle(Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
    }
}
