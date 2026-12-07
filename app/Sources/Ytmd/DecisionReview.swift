import SwiftUI
import YtmdIntegration

private struct ReviewSnapshot {
    var note: String?
    var fields = [String:String]()
    var file: URL?
    var problem = false
    static func load(_ d: RepoDecision) -> Self {
        guard let note = d.read() else { return Self(problem: FileManager.default.fileExists(atPath: d.note.path) || !FileManager.default.fileExists(atPath: d.repo.path)) }
        var s = Self(note: note)
        for k in ["Verdict","Recommendation","Seconds","Quote","File","Line","Commit","Code","Test"] { s.fields[k] = RepoDecision.field(k, in: note) }
        s.file = s.fields["File"].flatMap(d.safeFile); return s
    }
}
struct DecisionReview: ViewModifier {
    @Environment(AppState.self) private var state
    @Environment(\.scenePhase) private var phase
    @AppStorage("lastRepoDecision") private var saved = Data()
    @AppStorage("lastDecisionRequest") private var request = ""
    @State private var showing = false
    @State private var generation = 0
    @State private var snapshot = ReviewSnapshot()
    @State private var decision: RepoDecision?
    private var status: String { snapshot.problem ? "Couldn’t read the note" : snapshot.note == nil ? "Waiting for your agent" : "Decision ready" }
    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            if let d = decision {
                VStack(spacing: 0) { Divider(); HStack(spacing: 12) {
                    Image(systemName: snapshot.note == nil ? "doc.badge.clock" : "checkmark.circle").foregroundStyle(Theme.green)
                    VStack(alignment: .leading, spacing: 2) { Text(status).font(.headline); Text(snapshot.note == nil && !snapshot.problem ? "Paste the copied request into your agent, then return here." : d.question).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    Spacer(); Button(snapshot.note == nil ? "Details…" : "Review decision…") { generation += 1; showing = true }
                }.padding(.horizontal, 20).padding(.vertical, 10).background(.bar) }
            }
        }
        .task(id: saved) { decision = try? JSONDecoder().decode(RepoDecision.self, from: saved); snapshot = ReviewSnapshot(); generation += 1 }
        .onChange(of: phase) { _, phase in if phase == .active { generation += 1 } }
        .task(id: generation) { guard let d = decision else { return }; let result = await Task.detached(priority: .userInitiated) { ReviewSnapshot.load(d) }.value; if !Task.isCancelled { snapshot = result } }
        .sheet(isPresented: $showing) { if let d = decision { review(d) } }
    }
    private func review(_ d: RepoDecision) -> some View {
        let f = snapshot.fields
        return VStack(alignment: .leading, spacing: 16) {
            Label(d.repo.lastPathComponent.uppercased(), systemImage: "folder").font(.caption.weight(.semibold)).tracking(1).foregroundStyle(Theme.green)
            ScrollView { VStack(alignment: .leading, spacing: 16) {
                if let note = snapshot.note {
                    Text(f["Verdict"] ?? "Decision note").font(.headline).foregroundStyle(Theme.green)
                    Text(f["Recommendation"] ?? d.question).font(.title.weight(.semibold))
                    if let quote = f["Quote"] {
                        Divider(); section("What the speaker said", "“\(quote)”")
                        if let sec = f["Seconds"].flatMap(Double.init), let link = EvidenceLink(videoID: d.video, seconds: sec), URL(fileURLWithPath: state.activeLibrary).standardizedFileURL.path == URL(fileURLWithPath: d.library).standardizedFileURL.path {
                            let loaded = state.transcript?.video.id == d.video
                            let match = loaded && !quote.isEmpty && state.transcript?.passages.first(where: { abs($0.start-sec) < 0.001 })?.text.contains(quote) == true
                            HStack { Button(Format.timestamp(sec)) { showing = false; state.receiveEvidenceURL(link.url) }; Text(loaded ? (match ? "Quote matches saved captions" : "Quote differs from saved captions") : "Quote not checked").font(.caption).foregroundStyle(.secondary) }
                        } else { Text("Quote not checked · source unavailable").font(.caption) }
                    }
                    if let path = f["File"] { Divider(); section("What the code does", f["Code"] ?? "See cited file."); Text(path + ":" + (f["Line"] ?? "?") + " @ " + String((f["Commit"] ?? "unknown").prefix(10))).font(.caption.monospaced()); if let file = snapshot.file { Button("Open current file") { NSWorkspace.shared.open([file], withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"), configuration: .init()) } } }
                    if let test = f["Test"] { Divider(); section("Smallest test", test) }
                    DisclosureGroup("View original note") { Text(verbatim: note).textSelection(.enabled) }
                } else {
                    Text(status).font(.title.weight(.semibold)); Text(snapshot.problem ? "Check that the repo is accessible and the note is UTF-8 Markdown under 128 KiB." : "Paste the request into your agent. Return here after it writes the note."); Text(d.note.path).font(.caption.monospaced()).textSelection(.enabled)
                    if !request.isEmpty { Button("Copy request again") { state.copy(request) } }
                }
            }.frame(maxWidth: .infinity, alignment: .leading) }
            Divider(); HStack { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([snapshot.note == nil ? d.repo : d.note]) }; Button("Refresh") { generation += 1 }; Spacer(); Button("Done") { showing = false }.keyboardShortcut(.cancelAction) }
        }.padding(28).frame(width: 590, height: 560)
    }
    private func section(_ heading: String, _ body: String) -> some View { VStack(alignment: .leading, spacing: 5) { Text(heading).font(.headline); Text(verbatim: body).textSelection(.enabled) } }
}
