import Foundation
import YtmdIntegration

/// Installs the bundled CLI for the terminal and the skill for chosen agents.
/// Every step reports in plain words; nothing touches shell profiles.
enum SetupCLI {
    struct Report {
        var lines: [String] = []
        var failed = false
    }

    static var home: URL { URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true) }

    @MainActor
    static func run(agents: [AgentTarget], library: String) async -> Report {
        var report = Report()
        guard let script = CLIIntegration.bundledCLI else {
            return Report(lines: ["This copy of the app does not include the ytmd CLI. Rebuild it with make bundle."], failed: true)
        }
        // Check the prerequisite first: never put a `ytmd` on the user's
        // PATH that can't run (discovery would then prefer it).
        let pythonSupported = await Task.detached(priority: .userInitiated) { BundledCLI.systemPythonSupported }.value
        guard pythonSupported else {
            report.lines.append("The ytmd command and the skill need Python \(BundledCLI.minimumPython.major).\(BundledCLI.minimumPython.minor) or newer at \(BundledCLI.python). Install the Xcode command-line tools, then set up again. Nothing was installed.")
            report.failed = true
            return report
        }
        let source = URL(fileURLWithPath: script).deletingLastPathComponent()
        do {
            switch try BundledCLI.install(from: source, home: home) {
            case .linked(let link):
                report.lines.append("Installed ytmd at \(link).")
                if let path = await BundledCLI.terminalPath(), !BundledCLI.path(path, contains: BundledCLI.link(home: home).deletingLastPathComponent().path) {
                    report.lines.append("~/.local/bin is not on your PATH. Add it in your shell profile to run ytmd in Terminal: export PATH=\"$HOME/.local/bin:$PATH\"")
                }
            case .keptExisting(let link):
                report.lines.append("Kept the existing \(link); it was not installed by this app.")
            }
        } catch {
            report.lines.append("Could not install the CLI: \(error.localizedDescription)")
            report.failed = true
        }
        for agent in agents {
            do {
                try await CLIIntegration.installSkill(executable: script, target: agent, library: library)
                report.lines.append("Added the skill for \(agent.label). Restart it to pick it up.")
            } catch {
                report.lines.append("\(agent.label): \(error.localizedDescription)")
                report.failed = true
            }
        }
        return report
    }
}
