import SwiftUI
import YtmdIntegration

/// Settings → Agent Integration: which CLI the app uses, whether it is the
/// copy bundled in the app, skill status, and the setup sheet.
struct SetupSettingsSection: View {
    @Environment(AppState.self) private var state
    @State private var agentTarget: AgentTarget = .all
    @State private var confirmingSkillInstall = false
    @State private var showingSetup = false

    var body: some View {
        Section {
            LabeledContent("CLI") {
                HStack(spacing: Theme.Metrics.compact / 2) {
                    VStack(alignment: .trailing) {
                        Text(state.cliExecutable ?? "Not found")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(Theme.ink)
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
                .disabled(state.isInstallingSkill)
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
            Picker("Refresh skill for", selection: $agentTarget) {
                ForEach(AgentTarget.allCases) { target in Text(target.label).tag(target) }
            }
            .disabled(state.isInstallingSkill)
            HStack {
                Button("Set up CLI & skill…") { showingSetup = true }
                    .disabled(CLIIntegration.bundledCLI == nil)
                    .help(CLIIntegration.bundledCLI == nil ? "This build does not include the CLI" : "Install ytmd in ~/.local/bin and add the skill to your agents")
                Button(state.isInstallingSkill ? "Installing…" : "Refresh Skill…") { confirmingSkillInstall = true }
                    .disabled(state.isInstallingSkill || state.isCheckingCLI || !state.canInstallAgentSkill)
                Button(state.isCheckingCLI ? "Checking…" : "Check Again") { Task { await state.checkAgentIntegration() } }
                    .disabled(state.isCheckingCLI || state.isInstallingSkill)
            }
            note("The app works without an agent, and the CLI works with the app closed. No model API, account or background server.")
        } header: {
            Text("Agent Integration")
        } footer: {
            note("Browse evidence here; understand and apply it in your own agent.")
        }
        .font(Theme.Fonts.callout)
        .sheet(isPresented: $showingSetup) { SetupSheet().environment(state) }
        .confirmationDialog("Refresh the skill for \(agentTarget.label)?", isPresented: $confirmingSkillInstall, titleVisibility: .visible) {
            Button("Refresh Skill") {
                let target = agentTarget
                Task { await state.installAgentSkill(target: target) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Runs this CLI's skill installer, which writes user-level SKILL.md files. Shell profiles and library records are not changed.")
        }
    }

    private var source: String {
        guard let path = state.cliExecutable else { return "Choose the ytmd CLI or set it up from the app" }
        if BundledCLI.isBundled(path) { return "Bundled with the app, not on your PATH" }
        return state.cliPath.isEmpty ? "Installed on PATH" : "Chosen"
    }

    @ViewBuilder
    private func details(_ diagnostics: CLIDiagnostics) -> some View {
        LabeledContent("Version") {
            Text(diagnostics.version).font(Theme.Fonts.callout).monospacedDigit().foregroundStyle(Theme.muted)
        }
        if CLIIntegration.sameLibrary(diagnostics.library, state.activeLibrary) {
            note("The app and CLI use the same library.")
        } else {
            note("The CLI default library is \(diagnostics.library). Agent requests set YTMD_DIR to \(state.activeLibrary), so both read the same videos.")
        }
        if !diagnostics.ok {
            note("Some CLI dependencies are missing. Offline reading may still work; run ytmd doctor before importing.")
        }
        ForEach(diagnostics.warnings ?? []) { warning in note(warning.message) }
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
