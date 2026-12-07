import Foundation

/// The ytmd CLI, its SKILL.md and LICENSE ship inside the app at
/// `Contents/Resources/cli/`. The app can run that copy directly, and setup
/// installs a stable copy the user's terminal and agents can find.
public enum BundledCLI {
    /// The CLI's own floor (`ytmd` docstring: Python 3.9+).
    public static let minimumPython = (major: 3, minor: 9)
    public static let python = "/usr/bin/python3"
    public static let files = ["ytmd", "SKILL.md", "LICENSE"]
    static let bundleSuffix = "/Contents/Resources/cli/ytmd"

    /// `Resources/cli/ytmd` if this app bundle carries it.
    public static func script(resources: URL? = Bundle.main.resourceURL) -> String? {
        guard let path = resources?.appendingPathComponent("cli/ytmd").path,
              FileManager.default.fileExists(atPath: path) else { return nil }
        return path
    }

    /// The bundled script, only when the system Python can run it.
    public static func usableScript(resources: URL? = Bundle.main.resourceURL, pythonSupported: Bool = systemPythonSupported) -> String? {
        pythonSupported ? script(resources: resources) : nil
    }

    public static func isBundled(_ path: String) -> Bool {
        path.hasSuffix(bundleSuffix)
    }

    /// Parses `python3 --version` output such as "Python 3.9.6".
    public static func supports(pythonVersion output: String) -> Bool {
        let words = output.split(whereSeparator: \.isWhitespace)
        guard words.count >= 2, words[0] == "Python" else { return false }
        let parts = words[1].split(separator: ".").compactMap { Int($0) }
        guard parts.count >= 2 else { return false }
        return (parts[0], parts[1]) >= minimumPython
    }

    /// Checked once per launch. `/usr/bin/python3` is a shim that asks to
    /// install the developer tools when they are missing, so it only runs
    /// after the tools' own python3 is known to exist.
    public static let systemPythonSupported: Bool = {
        guard let developer = run("/usr/bin/xcode-select", ["-p"])?.trimmingCharacters(in: .whitespacesAndNewlines),
              FileManager.default.isExecutableFile(atPath: developer + "/usr/bin/python3"),
              let version = run(python, ["--version"]) else { return false }
        return supports(pythonVersion: version)
    }()

    private static func run(_ executable: String, _ arguments: [String]) -> String? {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = output
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? String(data: data, encoding: .utf8) : nil
    }

    // MARK: Install

    /// Refreshed on every setup, so app updates bring a new CLI along.
    public static func stableDirectory(home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/ytmd/cli", isDirectory: true)
    }

    public static func link(home: URL) -> URL {
        home.appendingPathComponent(".local/bin/ytmd")
    }

    public enum InstallOutcome: Equatable, Sendable {
        case linked(String)
        /// Something that is not our symlink already lives at the link path.
        case keptExisting(String)
    }

    /// Copies the bundled files to Application Support and points
    /// `~/.local/bin/ytmd` at that copy. Never edits shell profiles and never
    /// replaces a file or link it did not create.
    public static func install(from source: URL, home: URL) throws -> InstallOutcome {
        let fm = FileManager.default
        let stable = stableDirectory(home: home)
        try fm.createDirectory(at: stable, withIntermediateDirectories: true)
        for name in files {
            let staged = stable.appendingPathComponent("." + name + ".new")
            try? fm.removeItem(at: staged)
            try fm.copyItem(at: source.appendingPathComponent(name), to: staged)
            let destination = stable.appendingPathComponent(name)
            if fm.fileExists(atPath: destination.path) {
                _ = try fm.replaceItemAt(destination, withItemAt: staged)
            } else {
                try fm.moveItem(at: staged, to: destination)
            }
        }
        let script = stable.appendingPathComponent("ytmd")
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        let link = link(home: home)
        try fm.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let target = try? fm.destinationOfSymbolicLink(atPath: link.path) {
            let ours = URL(fileURLWithPath: target, relativeTo: link.deletingLastPathComponent()).standardizedFileURL.path == script.standardizedFileURL.path
            // A broken link is replaced only if it pointed at a copy this app made
            // (e.g. an older app location), never someone else's install mid-upgrade.
            let dangling = !fm.fileExists(atPath: link.path)
            let madeByUs = target.hasSuffix("/Contents/Resources/cli/ytmd") || target.hasSuffix("/Application Support/ytmd/cli/ytmd")
            guard ours || (dangling && madeByUs) else { return .keptExisting(link.path) }
            if ours { return .linked(link.path) }
            try fm.removeItem(at: link)
        } else if fm.fileExists(atPath: link.path) {
            return .keptExisting(link.path)
        }
        try fm.createSymbolicLink(at: link, withDestinationURL: script)
        return .linked(link.path)
    }

    /// Whether `directory` is one of the entries in a PATH string.
    public static func path(_ value: String, contains directory: String) -> Bool {
        let wanted = URL(fileURLWithPath: directory).standardizedFileURL.path
        return value.split(separator: ":").contains { URL(fileURLWithPath: String($0)).standardizedFileURL.path == wanted }
    }

    /// PATH as the user's terminal sees it. Apps opened from Finder get a
    /// minimal PATH, so ask the login shell. Nil if the shell fails.
    public static func terminalPath(environment: [String: String] = ProcessInfo.processInfo.environment) async -> String? {
        let shell = environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
        let marker = "__YTMD_PATH__="
        guard let result = try? await CommandRunner.run(executable: shell, arguments: ["-l", "-i", "-c", "printf '\\n\(marker)%s' \"$PATH\""], environment: environment, timeout: 5),
              result.status == 0,
              let text = String(data: result.stdout, encoding: .utf8),
              let range = text.range(of: marker, options: .backwards) else { return nil }
        return String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: First run

    public static func skillInstalled(home: URL) -> Bool {
        [".agents/skills/ytmd/SKILL.md", ".claude/skills/ytmd/SKILL.md"].contains {
            FileManager.default.fileExists(atPath: home.appendingPathComponent($0).path)
        }
    }

    /// Agents that look installed: their command is on the search path or
    /// their home folder exists. Pi and Codex share one skill file.
    public static func detectedAgents(home: URL, environment: [String: String] = BriefAgent.environment()) -> [AgentTarget] {
        let candidates: [(AgentTarget, BriefAgent, String)] = [(.pi, .pi, ".pi"), (.claude, .claude, ".claude"), (.codex, .codex, ".codex")]
        return candidates.compactMap { target, agent, folder in
            agent.executable(environment: environment) != nil || FileManager.default.fileExists(atPath: home.appendingPathComponent(folder).path) ? target : nil
        }
    }

    /// True when the app could set up something useful: it carries the CLI,
    /// and either no ytmd is on PATH or no agent has the skill.
    public static func setupNeeded(home: URL, environment: [String: String] = CLIIntegration.environment(), bundled: String? = script()) -> Bool {
        guard bundled != nil else { return false }
        let onPath = CLIIntegration.findExecutable(environment: environment, fallback: nil) != nil
        return !onPath || !skillInstalled(home: home)
    }
}
