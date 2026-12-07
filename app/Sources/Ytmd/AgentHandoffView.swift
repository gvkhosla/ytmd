import SwiftUI
import YtmdIntegration

/// Compose a task, not an AI answer. The agent remains in the user's own tool.
struct AgentHandoffView: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let handoff: AgentHandoff

    @State private var goal: AgentGoal = .explain
    @State private var task = ""
    @State private var additionalIDs: Set<String> = []
    @FocusState private var taskFocused: Bool

    private var additionalSources: [HandoffSource] {
        state.videos.filter { additionalIDs.contains($0.id) }
            .map { HandoffSource(id: $0.id, title: $0.title) }
    }
    @State private var repo: URL?
    @State private var pickerError = ""
    @AppStorage("lastRepoDecision") private var saved = Data()
    @AppStorage("lastDecisionRequest") private var savedRequest = ""
    private var decision: RepoDecision? {
        guard goal == .apply, let repo else { return nil }
        return RepoDecision(repo: repo, video: handoff.source.id, library: handoff.library, question: task, id: handoff.id)
    }
    private func pickRepo() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        panel.prompt = "Choose repository"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard FileManager.default.fileExists(atPath: url.appendingPathComponent(".git").path) else { pickerError = "Choose the root folder containing .git."; return }
        repo = url; pickerError = ""
    }
    private var prompt: String {
        handoff.prompt(goal: goal, task: task, additionalSources: additionalSources, executable: state.cliExecutable ?? "ytmd") + (decision.map { "\n" + $0.instruction } ?? "")
    }
    private var needsTask: Bool {
        goal == .apply && task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Use with your agent")
                    .font(.title3.weight(.semibold))
                Text(handoff.source.title)
                    .font(.callout)
                    .foregroundStyle(Theme.muted)
                    .lineLimit(2)
                Text(handoff.scope.label)
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
            }
            .padding(Theme.Metrics.wide)
            Divider()
            Form {
                Picker("Goal", selection: $goal) {
                    ForEach(AgentGoal.allCases) { goal in Text(goal.label).tag(goal) }
                }
                TextField(goal == .apply ? "What should this help you do?" : "Your question or task (optional)", text: $task, axis: .vertical)
                    .lineLimit(3...5)
                    .textFieldStyle(.roundedBorder)
                    .focused($taskFocused)
                    .accessibilityLabel("Your question or task")
                if goal == .apply {
                    Button(repo == nil ? "Apply to Repo…" : "Change Repository…") { pickRepo() }
                    if let decision { Text("Save decision to \(decision.note.path)").font(.caption).textSelection(.enabled) }
                    if !pickerError.isEmpty { Text(pickerError) }
                }
                if needsTask {
                    Text("Describe your project or task so the agent can make a useful connection.")
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                }
                if handoff.scope == .video {
                    let candidates = state.videos.filter { $0.id != handoff.source.id }
                    if !candidates.isEmpty {
                        DisclosureGroup("Include other visible saved videos") {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 8) {
                                    ForEach(candidates) { video in
                                        Toggle(video.title, isOn: Binding(
                                            get: { additionalIDs.contains(video.id) },
                                            set: { include in
                                                if include { additionalIDs.insert(video.id) }
                                                else { additionalIDs.remove(video.id) }
                                            }
                                        ))
                                        .toggleStyle(.checkbox)
                                    }
                                }
                            }
                            .frame(maxHeight: 120)
                            Text("Only these sources are authorized, not your whole library.")
                                .font(.caption)
                                .foregroundStyle(Theme.muted)
                        }
                    }
                }
                Section("Handoff") {
                    Text("Copy this request into Pi, Codex, or Claude Code. Your agent retrieves bounded evidence; the app does not run a model or send your library anywhere.")
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    LabeledContent("Library") {
                        Text(handoff.library)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .lineLimit(2)
                    }
                    Text("Every command in the request targets this exact library, even if your agent uses a different default.")
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                    DisclosureGroup("Request preview") {
                        ScrollView {
                            Text(prompt)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(height: 150)
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Text(needsTask ? "Describe your task above to enable copying." : "Requires the ytmd CLI and agent skill. Set them up in Settings.")
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Copy Agent Request") {
                    if let decision, let data = try? JSONEncoder().encode(decision) { savedRequest = prompt; saved = data }
                    state.copy(prompt)
                    state.banner = Banner(kind: .success, title: "Agent request copied", message: "Paste it into your agent. No captions were sent and nothing was executed.")
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.green)
                .keyboardShortcut(.defaultAction)
                .disabled(needsTask)
            }
            .padding(Theme.Metrics.group)
        }
        .frame(width: 620)
        .frame(minHeight: 480, idealHeight: 640)
        .onAppear { taskFocused = true }
    }
}
