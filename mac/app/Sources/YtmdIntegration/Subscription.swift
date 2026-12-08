import Foundation

/// A ChatGPT or Claude subscription, used through its official CLI (Codex or
/// Claude Code). ytmd only asks the CLI whether it is signed in and opens its
/// own login in Terminal; it never reads, copies, or stores the CLI's tokens.
public enum SubscriptionService: String, CaseIterable, Identifiable, Sendable {
    case chatgpt, claude

    public var id: String { rawValue }

    public static let codexInstallURL = URL(string: "https://developers.openai.com/codex/cli")!
    public static let claudeCodeInstallURL = URL(string: "https://docs.claude.com/en/docs/claude-code/setup")!

    public init?(agent: BriefAgent) {
        switch agent {
        case .codex: self = .chatgpt
        case .claude: self = .claude
        case .pi: return nil
        }
    }

    public var agent: BriefAgent {
        switch self {
        case .chatgpt: return .codex
        case .claude: return .claude
        }
    }

    /// The name people know: "ChatGPT" or "Claude".
    public var name: String {
        switch self {
        case .chatgpt: return "ChatGPT"
        case .claude: return "Claude"
        }
    }

    /// Secondary text: which CLI carries the subscription.
    public var via: String { "via \(agent.label)" }

    public var installURL: URL {
        switch self {
        case .chatgpt: return Self.codexInstallURL
        case .claude: return Self.claudeCodeInstallURL
        }
    }

    /// Asks the CLI whether it is signed in. Reads no credentials.
    public var statusArguments: [String] {
        switch self {
        case .chatgpt: return ["login", "status"]
        case .claude: return ["auth", "status"]
        }
    }

    /// The CLI's own subscription login, which opens the browser.
    public var loginArguments: [String] {
        switch self {
        case .chatgpt: return ["login"]
        case .claude: return ["auth", "login", "--claudeai"]
        }
    }

    /// Whether a failed brief's output reads like the CLI is signed out.
    public static func looksSignedOut(_ output: String) -> Bool {
        let text = output.lowercased()
        return ["not logged in", "not signed in", "please run /login", "please log in", "run codex login",
                "invalid api key", "unauthorized", "oauth token has expired"]
            .contains { text.contains($0) }
    }
}

public enum SubscriptionStatus: Equatable, Sendable {
    case notInstalled
    case signedOut
    /// `subscription` is true for a ChatGPT or claude.ai login, false for an
    /// API key or console login. `detail` is the CLI's own word for it.
    case signedIn(subscription: Bool, detail: String)
    case unknown(String)

    public var isSignedIn: Bool {
        if case .signedIn = self { return true }
        return false
    }

    public var isSubscription: Bool {
        if case .signedIn(true, _) = self { return true }
        return false
    }

    /// Known not to work: not installed or signed out. Unknown is not ruled out.
    public var isUnavailable: Bool { self == .notInstalled || self == .signedOut }
}

public enum SubscriptionCheck {
    /// Seconds before a status command is abandoned.
    public static let timeout: TimeInterval = 10

    /// `codex login status` prints "Logged in using ChatGPT" (or "using an API
    /// key") and exits 0, or "Not logged in" and exits nonzero.
    public static func parseCodex(exitStatus: Int32, output: String) -> SubscriptionStatus {
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let lower = output.lowercased()
        if lower.contains("not logged in") || lower.contains("logged out") { return .signedOut }
        if exitStatus == 0, let line = lines.first(where: { $0.lowercased().hasPrefix("logged in") }) {
            let method = line.range(of: "using ", options: .caseInsensitive).map { String(line[$0.upperBound...]) } ?? ""
            let detail = method.trimmingCharacters(in: CharacterSet(charactersIn: " .")).replacingOccurrences(of: "an ", with: "", options: .anchored)
            if detail.lowercased() == "chatgpt" { return .signedIn(subscription: true, detail: "ChatGPT") }
            return .signedIn(subscription: false, detail: detail.lowercased().contains("api key") ? "API key" : (detail.isEmpty ? "unknown" : detail))
        }
        let summary = lines.first(where: { !$0.isEmpty }).map { String($0.prefix(200)) } ?? "exit \(exitStatus)"
        return .unknown("codex login status: \(summary)")
    }

    /// `claude auth status` prints JSON with `loggedIn` and `authMethod`;
    /// "claude.ai" is a subscription, anything else is API billing.
    public static func parseClaude(exitStatus: Int32, output: String) -> SubscriptionStatus {
        guard let start = output.firstIndex(of: "{"), let end = output.lastIndex(of: "}"), start < end,
              let object = try? JSONSerialization.jsonObject(with: Data(output[start...end].utf8)) as? [String: Any],
              let loggedIn = object["loggedIn"] as? Bool else {
            let summary = output.split(whereSeparator: \.isNewline).first.map { String($0.prefix(200)) } ?? "exit \(exitStatus)"
            return .unknown("claude auth status: \(summary)")
        }
        guard loggedIn else { return .signedOut }
        let method = object["authMethod"] as? String ?? ""
        if method == "claude.ai" {
            let plan = (object["subscriptionType"] as? String).map { " (\($0))" } ?? ""
            return .signedIn(subscription: true, detail: "claude.ai" + plan)
        }
        return .signedIn(subscription: false, detail: method.isEmpty ? "API key" : method)
    }

    public static func parse(_ service: SubscriptionService, exitStatus: Int32, stdout: String, stderr: String) -> SubscriptionStatus {
        switch service {
        case .chatgpt: return parseCodex(exitStatus: exitStatus, output: stdout + "\n" + stderr)
        case .claude: return parseClaude(exitStatus: exitStatus, output: stdout)
        }
    }

    /// Runs the CLI's status command with the GUI-safe PATH.
    public static func check(_ service: SubscriptionService, environment: [String: String] = BriefAgent.environment(), timeout: TimeInterval = SubscriptionCheck.timeout) async -> SubscriptionStatus {
        guard let executable = service.agent.executable(environment: environment) else { return .notInstalled }
        do {
            let result = try await CommandRunner.run(executable: executable, arguments: service.statusArguments, environment: environment, timeout: timeout, outputLimit: 200_000)
            return parse(service, exitStatus: result.status,
                         stdout: String(decoding: result.stdout, as: UTF8.self),
                         stderr: String(decoding: result.stderr, as: UTF8.self))
        } catch IntegrationError.timedOut {
            return .unknown("\(service.agent.label) didn’t answer within \(Int(timeout)) seconds.")
        } catch {
            return .unknown(error.localizedDescription)
        }
    }

    /// Checks every service at once.
    public static func checkAll(environment: [String: String] = BriefAgent.environment(), timeout: TimeInterval = SubscriptionCheck.timeout) async -> [SubscriptionService: SubscriptionStatus] {
        await withTaskGroup(of: (SubscriptionService, SubscriptionStatus).self) { group in
            for service in SubscriptionService.allCases {
                group.addTask { (service, await check(service, environment: environment, timeout: timeout)) }
            }
            var result: [SubscriptionService: SubscriptionStatus] = [:]
            for await (service, status) in group { result[service] = status }
            return result
        }
    }
}

/// The CLI's own login, run in Terminal because it may need a TTY.
public enum SubscriptionLogin {
    /// A shell script that runs the official login with an absolute path.
    /// Every interpolated value is single-quoted.
    public static func script(_ service: SubscriptionService, executable: String, path: String) -> String {
        let command = ([executable] + service.loginArguments).map(AgentHandoff.shellQuote).joined(separator: " ")
        return """
        #!/bin/sh
        rm -f -- "$0"; rmdir -- "$(dirname -- "$0")" 2>/dev/null
        export PATH=\(AgentHandoff.shellQuote(path))
        clear
        echo \(AgentHandoff.shellQuote("Signing in to \(service.name) with \(service.agent.label)…"))
        \(command)
        echo
        echo 'You can close this window and return to ytmd.'

        """
    }

    /// Writes the script as an executable `.command` file in a private
    /// temporary folder; the app opens it in Terminal. The file removes itself.
    public static func commandFile(_ service: SubscriptionService, executable: String, environment: [String: String] = BriefAgent.environment(), directory: URL = FileManager.default.temporaryDirectory) throws -> URL {
        let folder = directory.appendingPathComponent("ytmd-sign-in-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = folder.appendingPathComponent("Sign in to \(service.name).command")
        try script(service, executable: executable, path: environment["PATH"] ?? "/usr/bin:/bin").write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        return file
    }
}
