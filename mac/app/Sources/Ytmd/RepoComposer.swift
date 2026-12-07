import SwiftUI
import YtmdIntegration

struct RepoComposer: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    @AppStorage("lastRepoDecision") private var saved = Data()
    @AppStorage("lastDecisionRequest") private var request = ""
    @State private var repo: URL?
    @State private var question = ""
    @State private var error = ""
    @FocusState private var focused: Bool
    let handoff: AgentHandoff
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label("REPO DECISION", systemImage: "folder").font(.caption.weight(.semibold)).tracking(1).foregroundStyle(Theme.green)
            Text("What are you deciding?").font(.system(size: 29, weight: .semibold))
            TextField("Should we adopt this approach to retries?", text: $question, axis: .vertical).lineLimit(2...4).textFieldStyle(.roundedBorder).focused($focused).accessibilityLabel("Decision question")
            Divider()
            LabeledContent("Source") { VStack(alignment: .trailing) { Text(handoff.source.title).lineLimit(2); Text(handoff.scope.label).font(.caption).foregroundStyle(.secondary) } }
            LabeledContent("Repository") { Button(repo?.lastPathComponent ?? "Choose folder…") {
                let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.allowsMultipleSelection = false
                guard p.runModal() == .OK, let url = p.url else { return }; guard FileManager.default.fileExists(atPath: url.appendingPathComponent(".git").path) else { error = "Choose the folder containing .git."; return }; repo = url; error = ""
            } }
            if !error.isEmpty { Text(error).foregroundStyle(.secondary) }
            Text("Your agent reads the selected source and writes one decision note. No code changes.").font(.callout).foregroundStyle(.secondary)
            Divider()
            HStack { Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction); Spacer(); Button("Copy Request", systemImage: "doc.on.doc") {
                guard let repo else { return }; let d = RepoDecision(repo: repo, video: handoff.source.id, library: handoff.library, question: question, id: handoff.id)
                request = handoff.prompt(goal: .apply, task: question, executable: state.cliExecutable ?? "ytmd") + "\n" + d.instruction
                state.copy(request); if let data = try? JSONEncoder().encode(d) { saved = data }; dismiss()
            }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(repo == nil || question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
        }.padding(30).frame(width: 540).onAppear { focused = true }
    }
}
