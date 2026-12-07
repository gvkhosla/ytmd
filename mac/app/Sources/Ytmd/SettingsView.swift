import SwiftUI
import YtmdIntegration

/// Where the library lives, which yt-dlp is used, and what the engine reports.
struct SettingsView: View {
    @Environment(AppState.self) private var state
    @State private var agentTarget: AgentTarget = .all
    @State private var confirmingSkillInstall = false
    @State private var skillStatus: String?

    var body: some View {
        @Bindable var state = state
        Form {
            Section("Library") {
                LabeledContent("Folder") {
                    HStack(spacing: 8) {
                        Text(state.libraryPath.isEmpty ? defaultLibrary : state.libraryPath)
                            .font(.callout.monospaced())
                            .foregroundStyle(state.libraryPath.isEmpty ? Theme.muted : Theme.ink)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        Button("Choose…") { state.chooseLibraryFolder() }
                        if !state.libraryPath.isEmpty {
                            Button("Use Default") { state.libraryPath = "" }
                        }
                    }
                    .disabled(state.isImporting)
                }
                LabeledContent("Database") {
                    Text(state.doctor?.database ?? "not found")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                LabeledContent("Contents") {
                    Text(contentsSummary)
                        .foregroundStyle(Theme.muted)
                }
                HStack {
                    Button("Reveal in Finder") {
                        if let path = state.doctor?.library { state.reveal(path) }
                    }
                    .disabled(state.doctor == nil)
                    Button("Export All Markdown") { Task { await state.exportAll() } }
                        .disabled((state.doctor?.videos ?? 0) == 0)
                }
            }

            briefs

            agentIntegration

            Section("yt-dlp") {
                LabeledContent("Executable") {
                    HStack(spacing: 8) {
                        Text(state.ytDlpPath.isEmpty ? (state.doctor?.ytDlpPath ?? "not found") : state.ytDlpPath)
                            .font(.callout.monospaced())
                            .foregroundStyle(Theme.ink)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        Button("Choose…") { state.chooseYtDlpBinary() }
                        if !state.ytDlpPath.isEmpty {
                            Button("Auto-detect") { state.ytDlpPath = "" }
                        }
                    }
                    .disabled(state.isImporting)
                }
                LabeledContent("Version") {
                    Text(state.doctor?.ytDlpVersion ?? "unknown")
                        .font(Theme.durationFont())
                        .foregroundStyle(Theme.muted)
                }
                if let problem = state.doctor?.ytDlpError {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(Theme.ink)
                        .accessibilityLabel("yt-dlp diagnostic: \(problem)")
                } else {
                    Label("yt-dlp found. YouTube connectivity has not been checked.", systemImage: "checkmark.circle")
                        .font(.callout)
                        .foregroundStyle(Theme.muted)
                }
                Text("yt-dlp is used only to read metadata and one caption track. The app never downloads media and never transcribes audio.")
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Engine") {
                LabeledContent("Engine version", value: Engine.version)
                LabeledContent("Library schema", value: "\(state.doctor?.schema ?? 0)")
                ForEach(state.doctor?.notes ?? [], id: \.self) { note in
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 680, height: 660)
        .task {
            await state.loadDoctor()
            await state.checkAgentIntegration()
        }
        .confirmationDialog("Install the skill for \(agentTarget.label)?", isPresented: $confirmingSkillInstall, titleVisibility: .visible) {
            Button("Install / Refresh Skill") {
                let target = agentTarget
                skillStatus = nil
                Task {
                    await state.installAgentSkill(target: target)
                    if state.cliProblem == nil {
                        skillStatus = "Skill installed. Restart \(target.label) to discover it."
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Runs the selected CLI's skill installer. It writes or refreshes user-level SKILL.md files for these agents. No dependencies, shell profiles, or library records are changed.")
        }
    }

    @ViewBuilder
    private var briefs: some View {
        @Bindable var state = state
        Section("Briefs") {
            Picker("Write briefs with", selection: $state.briefAgentChoice) {
                Text(automaticLabel).tag("")
                ForEach(BriefAgent.allCases) { agent in
                    Text(agent.executable() == nil ? "\(agent.label) (not installed)" : agent.label)
                        .tag(agent.rawValue)
                }
            }
            Toggle("Write a brief whenever I save a video", isOn: $state.autoBrief)
            Text("Your agent reads only the saved captions, with its tools turned off, and prints a brief. Nothing is uploaded by ytmd. Briefs are saved as JSON in \(state.activeLibrary)/briefs.")
                .font(.caption)
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var automaticLabel: String {
        BriefAgent.resolve(preferred: nil).map { "Automatic (\($0.0.label))" } ?? "Automatic (none found)"
    }

    @ViewBuilder
    private var agentIntegration: some View {
        Section("Agent Integration") {
            Text("Browse evidence here. Understand and apply it in your own agent.")
                .font(.callout)
            LabeledContent("CLI") {
                HStack {
                    Text(state.cliExecutable ?? "not found")
                        .font(.system(.caption, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Button("Choose…") { state.chooseCLIExecutable() }
                    if !state.cliPath.isEmpty {
                        Button("Auto-detect") { state.cliPath = "" }
                    }
                }
                .disabled(state.isInstallingSkill)
            }
            if let diagnostics = state.cliDiagnostics {
                LabeledContent("CLI version", value: diagnostics.version)
                LabeledContent("CLI default library") {
                    Text(diagnostics.library)
                        .font(.system(.caption, design: .monospaced))
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
                if !CLIIntegration.sameLibrary(diagnostics.library, state.activeLibrary) {
                    Text("The CLI default differs from this app's library. Copied agent requests explicitly set YTMD_DIR to \(state.activeLibrary), so both use the same saved sources. No global settings are changed.")
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Label("The app and CLI use the same library.", systemImage: "checkmark.circle")
                        .font(.caption)
                }
                if !diagnostics.ok {
                    Text("Some CLI dependencies are missing. Offline reading may still work. Review ytmd doctor before importing; nothing was installed automatically.")
                        .font(.caption)
                }
                ForEach(diagnostics.warnings ?? []) { warning in
                    Text(warning.message)
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !diagnostics.supportsSkillInstall {
                    Text("Use ytmd 0.7 or newer to install the packaged skill here. Update the CLI with your original installation method.")
                        .font(.caption)
                }
            }
            if let problem = state.cliProblem {
                Text(problem)
                    .font(.callout)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button(state.isCheckingCLI ? "Checking…" : "Check CLI") {
                    Task { await state.checkAgentIntegration() }
                }
                .disabled(state.isCheckingCLI || state.isInstallingSkill)
                Link("CLI setup instructions", destination: URL(string: "https://gvkhosla.github.io/ytmd/llms.txt")!)
            }
            ForEach(state.installedSkills) { skill in
                LabeledContent(skill.path.contains("/.claude/") ? "Claude Code skill" : "Pi / Codex skill", value: skill.label)
                    .font(.caption)
            }
            Picker("Agent", selection: $agentTarget) {
                ForEach(AgentTarget.allCases) { target in Text(target.label).tag(target) }
            }
            .disabled(state.isInstallingSkill)
            Button(state.isInstallingSkill ? "Installing skill…" : "Install / Refresh Skill…") {
                confirmingSkillInstall = true
            }
            .disabled(state.isInstallingSkill || state.isCheckingCLI || !state.canInstallAgentSkill)
            if let skillStatus {
                Text(skillStatus).font(.callout)
            }
            Text("The app stays usable without an agent. The CLI stays usable with the app closed. No model API, account, or background server is required.")
                .font(.caption)
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var defaultLibrary: String {
        state.activeLibrary
    }

    private var contentsSummary: String {
        guard let doctor = state.doctor else { return "not loaded" }
        return "\(doctor.videos) videos · \(doctor.passages) passages · \(doctor.markdownFiles) Markdown files"
    }
}

/// One place for engine outcomes, so failures are never silent.
struct BannerView: View {
    @Environment(AppState.self) private var state
    let banner: Banner

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(iconColor)
                .font(.callout)
            VStack(alignment: .leading, spacing: 3) {
                Text(banner.title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Theme.ink)
                Text(banner.message)
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                if let code = banner.code {
                    Text(code)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(Theme.muted)
                }
            }
            Spacer(minLength: 0)
            if let command = banner.command {
                Button("Copy command") { state.copy(command) }
                    .buttonStyle(.borderless)
                    .help("Copy the equivalent CLI command")
            }
            Button {
                state.banner = nil
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Dismiss message")
        }
        .padding(Theme.Metrics.compact)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Theme.Metrics.controlRadius))
        .hairlineBorder()
        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
        .frame(maxWidth: 520)
        .padding(Theme.Metrics.group)
        .transition(.opacity)
        .accessibilityElement(children: .contain)
    }

    private var icon: String {
        switch banner.kind {
        case .error: return "exclamationmark.triangle.fill"
        case .success: return "checkmark.circle.fill"
        case .info: return "info.circle"
        }
    }

    private var iconColor: Color {
        switch banner.kind {
        case .error: return .orange
        case .success: return Theme.green
        case .info: return Theme.muted
        }
    }
}
