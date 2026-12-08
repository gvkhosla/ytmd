import SwiftUI
import YtmdIntegration

/// One screen: put ytmd on the terminal PATH and teach chosen agents the skill.
struct SetupSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var detected: [AgentTarget] = []
    @State private var chosen: Set<AgentTarget> = []
    @State private var running = false
    @State private var report: SetupCLI.Report?

    private static let width: CGFloat = 440

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Metrics.group) {
            VStack(alignment: .leading, spacing: Theme.Metrics.compact / 2) {
                Text("Use ytmd from your coding agent too")
                    .font(Theme.Fonts.headline)
                    .foregroundStyle(Theme.ink)
                Text("Installs the ytmd command in ~/.local/bin and adds its skill to the agents you choose. Your shell profile is not changed. Optional; you can do this later in Settings → Advanced.")
                    .font(Theme.Fonts.callout)
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            agents
            if let report { outcome(report) }
            Divider()
            buttons
        }
        .padding(Theme.Metrics.wide)
        .frame(width: Self.width)
        .animation(Theme.motion(reduceMotion), value: report?.lines)
        .task {
            detected = BundledCLI.detectedAgents(home: SetupCLI.home)
            chosen = Set(detected)
        }
    }

    @ViewBuilder
    private var agents: some View {
        VStack(alignment: .leading, spacing: Theme.Metrics.compact / 2) {
            Text("Agents").sectionLabelStyle()
            if detected.isEmpty {
                Text("No Pi, Claude Code or Codex found. The command is still installed.")
                    .font(Theme.Fonts.callout)
                    .foregroundStyle(Theme.muted)
            }
            ForEach(detected) { agent in
                Toggle(agent.label, isOn: Binding(
                    get: { chosen.contains(agent) },
                    set: { if $0 { chosen.insert(agent) } else { chosen.remove(agent) } }
                ))
                .toggleStyle(.checkbox)
                .font(Theme.Fonts.body)
            }
        }
        .disabled(running || report != nil)
    }

    private func outcome(_ report: SetupCLI.Report) -> some View {
        VStack(alignment: .leading, spacing: Theme.Metrics.compact / 2) {
            ForEach(report.lines, id: \.self) { line in
                Text(line)
                    .font(Theme.Fonts.callout)
                    .foregroundStyle(Theme.ink)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var buttons: some View {
        HStack {
            if report == nil {
                Button("Not now") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if running { ProgressView().controlSize(.small).accessibilityLabel("Setting up") }
                Button("Set up") { Task { await setUp() } }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(running)
            } else {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .font(Theme.Fonts.callout)
    }

    private func setUp() async {
        running = true
        let agents = AgentTarget.allCases.filter { chosen.contains($0) }
        report = await SetupCLI.run(agents: agents, library: state.activeLibrary)
        running = false
        await state.checkAgentIntegration()
    }
}
