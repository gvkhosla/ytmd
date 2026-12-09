import Foundation
import Darwin

public struct CommandResult: Sendable {
    public let status: Int32
    public let stdout: Data
    public let stderr: Data
}

public enum IntegrationError: Error, LocalizedError {
    case missingCLI, timedOut, outputTooLarge, invalidResponse, cancelled, commandFailed(String)
    public var errorDescription: String? {
        switch self {
        case .missingCLI: return "The ytmd CLI was not found. Install it separately or choose its executable."
        case .timedOut: return "The ytmd command timed out. Check the executable and try again."
        case .outputTooLarge: return "The ytmd command returned too much output."
        case .invalidResponse: return "The executable did not return ytmd diagnostics. Choose the headless ytmd CLI, not the Mac app."
        case .cancelled: return "Stopped."
        case .commandFailed(let message): return message
        }
    }
}

/// Direct argv execution, never a shell. File-backed output avoids pipe
/// deadlocks; execution time and the amount of output read are bounded.
public enum CommandRunner {
    /// `onOutput` receives stdout as it is written, in order, for streaming replies.
    public static func run(executable: String, arguments: [String], environment: [String: String], timeout: TimeInterval = 12, input: Data? = nil, directory: URL? = nil, outputLimit: Int = 1_000_000, onOutput: (@Sendable (Data) -> Void)? = nil) async throws -> CommandResult {
        let flag = CancelFlag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    do { continuation.resume(returning: try runSync(executable: executable, arguments: arguments, environment: environment, timeout: timeout, input: input, directory: directory, outputLimit: outputLimit, flag: flag, onOutput: onOutput)) }
                    catch { continuation.resume(throwing: error) }
                }
            }
        } onCancel: {
            flag.cancel()
        }
    }

    /// Lets a cancelled Swift task stop the child process it started.
    private final class CancelFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return value }
        func cancel() { lock.lock(); value = true; lock.unlock() }
    }

    private static func runSync(executable: String, arguments: [String], environment: [String: String], timeout: TimeInterval, input: Data?, directory: URL?, outputLimit: Int, flag: CancelFlag, onOutput: (@Sendable (Data) -> Void)?) throws -> CommandResult {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ytmd-agent-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let outURL = root.appendingPathComponent("stdout")
        let errURL = root.appendingPathComponent("stderr")
        FileManager.default.createFile(atPath: outURL.path, contents: nil)
        FileManager.default.createFile(atPath: errURL.path, contents: nil)
        let out = try FileHandle(forWritingTo: outURL)
        let err = try FileHandle(forWritingTo: errURL)
        defer { try? out.close(); try? err.close() }
        let stdin: FileHandle
        if let input {
            // A file, not a pipe: large prompts cannot deadlock a child that
            // has not started reading yet.
            let inURL = root.appendingPathComponent("stdin")
            try input.write(to: inURL, options: .atomic)
            stdin = try FileHandle(forReadingFrom: inURL)
        } else {
            stdin = try FileHandle(forReadingFrom: URL(fileURLWithPath: "/dev/null"))
        }
        defer { try? stdin.close() }
        // A task cancelled before we got here must not start anything.
        if flag.isCancelled { throw IntegrationError.cancelled }
        let pid = try spawn(executable: executable, arguments: arguments, environment: environment,
                            directory: directory ?? root, stdin: stdin.fileDescriptor,
                            stdout: out.fileDescriptor, stderr: err.fileDescriptor)
        // The child leads its own process group, so everything it starts can
        // be ended together, including workers that outlive the launcher.
        var reaped = false
        var waitStatus: Int32 = 0
        defer {
            ProcessTree.stopGroup(pid)
            if !reaped { _ = waitpid(pid, &waitStatus, 0) }
        }
        let reader = onOutput == nil ? nil : try? FileHandle(forReadingFrom: outURL)
        defer { try? reader?.close() }
        var delivered = 0
        func deliver() {
            guard let onOutput, let reader else { return }
            // Bounded reads: a burst of output can't be handed on past the limit.
            while delivered < outputLimit,
                  let data = try? reader.read(upToCount: min(65_536, outputLimit - delivered)), !data.isEmpty {
                delivered += data.count
                onOutput(data)
            }
        }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var failure: IntegrationError?
        while true {
            let result = waitpid(pid, &waitStatus, WNOHANG)
            if result == pid { reaped = true; break }
            if result == -1 && errno != EINTR { reaped = true; break }
            if flag.isCancelled { failure = .cancelled; break }
            if ProcessInfo.processInfo.systemUptime >= deadline { failure = .timedOut; break }
            if fileSize(outURL) + fileSize(errURL) > outputLimit { failure = .outputTooLarge; break }
            deliver()
            Thread.sleep(forTimeInterval: 0.02)
        }
        if let failure {
            // Some helpers move to their own group while still our children;
            // stop those by tree as well as the group.
            ProcessTree.stop([pid] + ProcessTree.descendants(of: pid))
            throw failure
        }
        guard fileSize(outURL) + fileSize(errURL) <= outputLimit else { throw IntegrationError.outputTooLarge }
        if flag.isCancelled { throw IntegrationError.cancelled }
        deliver()
        // Exit code, or the signal number for a killed child (as Process reports it).
        let signal = waitStatus & 0x7f
        let status = signal == 0 ? (waitStatus >> 8) & 0xff : signal
        return CommandResult(status: status, stdout: try Data(contentsOf: outURL), stderr: try Data(contentsOf: errURL))
    }

    /// `posix_spawn` in a new process group with only stdin/out/err
    /// inherited. `Process` can't create a process group.
    private static func spawn(executable: String, arguments: [String], environment: [String: String], directory: URL, stdin: Int32, stdout: Int32, stderr: Int32) throws -> pid_t {
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
        posix_spawnattr_setpgroup(&attributes, 0)
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, stdin, 0)
        posix_spawn_file_actions_adddup2(&actions, stdout, 1)
        posix_spawn_file_actions_adddup2(&actions, stderr, 2)
        posix_spawn_file_actions_addchdir_np(&actions, directory.path)
        let argv: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
        var pid: pid_t = 0
        let code = posix_spawn(&pid, executable, &actions, &attributes, argv, envp)
        guard code == 0 else {
            throw IntegrationError.commandFailed("Couldn’t start \(URL(fileURLWithPath: executable).lastPathComponent): \(String(cString: strerror(code))).")
        }
        return pid
    }

    private static func fileSize(_ url: URL) -> Int {
        // URL resource values cache the first observed size. Use a fresh stat
        // while the child is writing, or the output limit would never fire.
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? NSNumber)?.intValue ?? 0
    }
}

/// Child processes of this app, for stopping an agent with its helpers, or
/// everything the app started when it quits.
public enum ProcessTree {
    /// Every process below `pid`, children before grandchildren.
    public static func descendants(of pid: pid_t) -> [pid_t] {
        var found: [pid_t] = []
        var frontier = [pid]
        while let parent = frontier.popLast() {
            var buffer = [pid_t](repeating: 0, count: 256)
            let count = proc_listchildpids(parent, &buffer, Int32(buffer.count * MemoryLayout<pid_t>.size))
            guard count > 0 else { continue }
            let children = buffer.prefix(Int(count)).filter { $0 > 0 }
            found.append(contentsOf: children)
            frontier.append(contentsOf: children)
        }
        return found
    }

    /// SIGTERM, then SIGKILL whatever is still alive after `grace` seconds.
    public static func stop(_ pids: [pid_t], grace: TimeInterval = 0.3) {
        guard !pids.isEmpty else { return }
        for pid in pids { kill(pid, SIGTERM) }
        let deadline = ProcessInfo.processInfo.systemUptime + grace
        while pids.contains(where: { kill($0, 0) == 0 && !isZombie($0) }) && ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        for pid in pids where kill(pid, 0) == 0 { kill(pid, SIGKILL) }
    }

    /// Ends a process group (SIGTERM, then SIGKILL after `grace`). Free when
    /// the group is already empty.
    public static func stopGroup(_ group: pid_t, grace: TimeInterval = 0.3) {
        guard group > 1, kill(-group, 0) == 0 else { return }
        kill(-group, SIGTERM)
        let deadline = ProcessInfo.processInfo.systemUptime + grace
        while kill(-group, 0) == 0 && ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if kill(-group, 0) == 0 { kill(-group, SIGKILL) }
    }

    /// Stops every process this app started, for quitting.
    public static func stopAllChildren() {
        stop(descendants(of: getpid()))
    }

    private static func isZombie(_ pid: pid_t) -> Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return true }
        return info.pbi_status == SZOMB
    }
}

public struct CLIWarning: Decodable, Sendable, Identifiable {
    public let code: String
    public let message: String
    public var id: String { code }
}

public struct CLIDiagnostics: Decodable, Sendable {
    public let version: String
    public let ok: Bool
    public let library: String
    public let fts5: Bool
    public let ytDlp: String?
    public let warnings: [CLIWarning]?

    enum CodingKeys: String, CodingKey {
        case version, ok, library, fts5, warnings
        case ytDlp = "yt_dlp"
    }

    public var supportsSkillInstall: Bool {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2, let major = Int(parts[0]), let minor = Int(parts[1]), major >= 0, minor >= 0 else { return false }
        return major > 0 || minor >= 7
    }
}

public struct InstalledSkill: Decodable, Sendable, Identifiable {
    public let path: String
    public let exists: Bool
    public let matches: Bool
    public var id: String { path }
    public var label: String { matches ? "Ready" : exists ? "Differs from this CLI" : "Not installed" }
}

public enum AgentTarget: String, CaseIterable, Identifiable, Sendable {
    case pi, codex, claude, all
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .pi: return "Pi"
        case .codex: return "Codex"
        case .claude: return "Claude Code"
        case .all: return "All supported agents"
        }
    }
}

public enum CLIIntegration {
    public static func environment(_ source: [String: String] = ProcessInfo.processInfo.environment, home: String = NSHomeDirectory()) -> [String: String] {
        var result = source
        let directories = (source["PATH"] ?? "/usr/bin:/bin").split(separator: ":").map(String.init) + [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        var seen: Set<String> = []
        result["PATH"] = directories.filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: ":")
        return result
    }

    /// A chosen override, else the first ytmd on PATH, else the copy bundled
    /// in the app (when the system Python can run it).
    public static func findExecutable(override: String = "", environment: [String: String] = environment(), fallback: @autoclosure () -> String? = BundledCLI.usableScript()) -> String? {
        if !override.isEmpty {
            let path = (override as NSString).expandingTildeInPath
            return FileManager.default.isExecutableFile(atPath: path) ? path : nil
        }
        for directory in (environment["PATH"] ?? "").split(separator: ":") {
            let path = String(directory) + "/ytmd"
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return fallback()
    }

    /// The copy inside the app bundle, if it ships one.
    public static var bundledCLI: String? { BundledCLI.script() }

    /// The bundled copy runs with the system Python whose version was
    /// checked, not whatever `python3` its shebang finds first on PATH.
    static func invocation(_ executable: String, _ arguments: [String]) -> (String, [String]) {
        BundledCLI.isBundled(executable) ? (BundledCLI.python, [executable] + arguments) : (executable, arguments)
    }

    static func run(_ executable: String, _ arguments: [String], environment: [String: String] = environment()) async throws -> CommandResult {
        let (program, argv) = invocation(executable, arguments)
        return try await CommandRunner.run(executable: program, arguments: argv, environment: environment)
    }

    public static func diagnose(executable: String) async throws -> CLIDiagnostics {
        let result = try await run(executable, ["doctor", "--json"])
        guard result.status == 0 || result.status == 1,
              let data = try? JSONDecoder().decode(CLIDiagnostics.self, from: result.stdout) else {
            throw IntegrationError.invalidResponse
        }
        return data
    }

    public static func skillStatus(executable: String) async throws -> [InstalledSkill] {
        let result = try await run(executable, ["skill", "--agent", "all", "--status", "--json"])
        struct Status: Decodable { let files: [InstalledSkill] }
        guard result.status == 0 else {
            struct Failure: Decodable {
                struct Body: Decodable { let code: String; let message: String }
                let error: Body
            }
            let failure = try? JSONDecoder().decode(Failure.self, from: result.stderr)
            if failure?.error.code == "usage" {
                // Early 0.7 builds predate the skill subcommand. A version
                // number alone is not a capability check.
                throw IntegrationError.commandFailed("This CLI build does not support packaged skill setup. Choose a current ytmd build with the skill command, or install the skill using the CLI's installer. No files were changed.")
            }
            throw IntegrationError.commandFailed(failure?.error.message ?? "This CLI could not find its packaged skill. Reinstall using the checksummed installer, then check again.")
        }
        guard let status = try? JSONDecoder().decode(Status.self, from: result.stdout) else {
            throw IntegrationError.invalidResponse
        }
        return status.files
    }

    public static func installSkill(executable: String, target: AgentTarget, library: String) async throws {
        var env = environment()
        env["YTMD_DIR"] = library
        let result = try await run(executable, ["skill", "--agent", target.rawValue, "--json"], environment: env)
        guard result.status == 0 else {
            let message = String(data: result.stderr, encoding: .utf8) ?? "Skill installation failed."
            throw IntegrationError.commandFailed(message.isEmpty ? "Skill installation failed." : message)
        }
        guard let body = try? JSONSerialization.jsonObject(with: result.stdout) as? [String: Any], body["status"] is String else {
            throw IntegrationError.invalidResponse
        }
    }

    public static func sameLibrary(_ left: String, _ right: String) -> Bool {
        func canonical(_ value: String) -> String {
            URL(fileURLWithPath: (value as NSString).expandingTildeInPath).standardizedFileURL.resolvingSymlinksInPath().path
        }
        return canonical(left) == canonical(right)
    }
}
