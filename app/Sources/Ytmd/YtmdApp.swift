import SwiftUI

@main
struct YtmdApp: App {
    @State private var state = AppState()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(state)
                .task { await state.start() }
        }
        .defaultSize(width: 1180, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add Video…") { state.showAddSheet = true }
                    .keyboardShortcut("n", modifiers: .command)
            }
            CommandGroup(after: .saveItem) {
                Button("Export All Markdown") { Task { await state.exportAll() } }
                Divider()
                Button("Copy Video Markdown") {
                    guard let selection = state.selection else { return }
                    Task { await state.copyMarkdown(videoID: selection) }
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(state.selection == nil)
                Button("Copy Transcript") { state.copyTranscript() }
                    .disabled(state.transcript == nil)
            }
            CommandGroup(after: .sidebar) {
                Button("Refresh Library") { Task { await state.reload() } }
                    .keyboardShortcut("r", modifiers: .command)
                Button("Search Transcripts") { state.searchScope = .transcripts }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .help) {
                Link("ytmd on GitHub", destination: URL(string: "https://github.com/gvkhosla/ytmd")!)
                Link("Agent guide", destination: URL(string: "https://gvkhosla.github.io/ytmd/llms.txt")!)
            }
        }

        Settings {
            SettingsView()
                .environment(state)
        }
    }
}
