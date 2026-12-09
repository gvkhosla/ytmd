import SwiftUI
import YtmdIntegration

/// Quitting stops the agents and yt-dlp runs the app started, so they don't
/// keep using quota or the network after the window is gone.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillTerminate(_ notification: Notification) {
        ProcessTree.stopAllChildren()
    }
}

@main
struct YtmdApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var state = AppState()

    init() {
        InterFont.register()
    }
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(state)
                .task { await state.start() }
                .onOpenURL { state.receiveEvidenceURL($0) }
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { Task { await state.refreshWhenActive() } }
                }
        }
        .handlesExternalEvents(matching: ["*"])
        .defaultSize(width: 1240, height: 820)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add Video…") { state.showAddSheet = true }
                    .keyboardShortcut("n", modifiers: .command)
                Button("Follow Channel…") { state.showFollowSheet = true }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
            }
            CommandGroup(after: .saveItem) {
                Button(state.resolvedBriefWriter == nil ? "Save" : "Save & Brief") {
                    if let video = state.saveableVideo { Task { await state.save(video) } }
                }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(state.saveableVideo == nil)
                Button("Copy Transcript") { state.copyTranscript() }
                    .disabled(state.transcript == nil)
                Button(state.selection.flatMap { state.brief(for: $0) } == nil ? "Write Brief" : "Rewrite Brief") {
                    if let id = state.selection { state.writeBrief(for: id) }
                }
                .keyboardShortcut("b", modifiers: [.command, .option])
                .disabled(state.path.isEmpty || state.transcript == nil)
                if state.agentHandoffReady {
                    Button("Copy for Your Agent") { state.copyAgentRequest() }
                        .keyboardShortcut("a", modifiers: [.command, .shift])
                        .disabled(state.transcript == nil)
                }
            }
            CommandGroup(after: .sidebar) {
                Button(state.isReloading || state.isLoadingFeeds ? "Refreshing…" : "Refresh") { Task { await state.refreshAll() } }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(state.isReloading || state.isLoadingFeeds)
                Button("Back") { if !state.path.isEmpty { state.path.removeLast() } }
                    .keyboardShortcut("[", modifiers: .command)
                    .disabled(state.path.isEmpty)
                Divider()
                Button("Inbox") { state.destination = .inbox }
                    .keyboardShortcut("1", modifiers: .command)
                Button("Library") { state.destination = .library }
                    .keyboardShortcut("2", modifiers: .command)
                Divider()
                Button("Brief") { state.detailTab = .brief }
                    .keyboardShortcut("b", modifiers: [.command, .shift])
                    .disabled(state.path.isEmpty)
                Button("Transcript") { state.detailTab = .transcript }
                    .keyboardShortcut("t", modifiers: [.command, .shift])
                    .disabled(state.path.isEmpty)
                Button("Ask About This Video") {
                    state.detailTab = .brief
                    state.askFocusPending = true
                }
                .keyboardShortcut("l", modifiers: .command)
                .disabled(state.path.isEmpty || state.transcript == nil)
            }
            CommandGroup(replacing: .help) {
                Link("ytmd on GitHub", destination: URL(string: "https://github.com/gvkhosla/ytmd")!)
                Link("Using ytmd with Coding Agents", destination: URL(string: "https://gvkhosla.github.io/ytmd/llms.txt")!)
            }
        }

        Settings {
            SettingsView()
                .environment(state)
        }
    }
}
