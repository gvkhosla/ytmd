import Foundation

/// A writer ready to run one prompt: an agent CLI found on this Mac, or a
/// model API with its key already read from the Keychain.
public enum PromptWriter: Sendable {
    case agent(BriefAgent, executable: String)
    case api(BriefAPIProvider, key: String, model: String? = nil)

    /// Stored on briefs and answers as their writer.
    public var label: String {
        switch self {
        case .agent(let agent, _): return agent.label
        case .api(let provider, _, _): return provider.label
        }
    }
}

/// Runs one prompt with a resolved writer and returns the model's text. Briefs
/// and Ask share it, so both get the same sandboxing, limits, and errors.
public enum PromptRunner {
    /// - Parameters:
    ///   - onText: when set and the writer can stream (Claude Code), receives the
    ///     reply so far each time it grows. Other writers call it once at the end.
    public static func run(
        _ prompt: String,
        with writer: PromptWriter,
        timeout: TimeInterval = 300,
        transport: BriefTransport = URLSessionBriefTransport.shared,
        onText: (@Sendable (String) -> Void)? = nil
    ) async throws -> String {
        let text: String
        switch writer {
        case .agent(let agent, let executable):
            text = try await runAgent(prompt, agent: agent, executable: executable, timeout: timeout, onText: onText)
        case .api(let provider, let key, let model):
            text = try await runAPI(prompt, provider: provider, key: key, model: model, timeout: timeout, transport: transport)
        }
        onText?(text)
        return text
    }

    private static func runAgent(_ prompt: String, agent: BriefAgent, executable: String, timeout: TimeInterval, onText: (@Sendable (String) -> Void)?) async throws -> String {
        let streaming = onText != nil && agent.canStream
        let reader = streaming ? AgentStreamReader() : nil
        let result: CommandResult
        do {
            result = try await CommandRunner.run(
                executable: executable,
                arguments: agent.arguments(streaming: streaming),
                environment: BriefAgent.environment(),
                timeout: timeout,
                input: Data(prompt.utf8),
                directory: BriefAgent.workingDirectory(),
                outputLimit: 4_000_000,
                onOutput: reader.map { reader in
                    { @Sendable data in if let text = reader.feed(data) { onText?(text) } }
                }
            )
        } catch IntegrationError.timedOut {
            throw BriefError.agentFailed("\(agent.label) took longer than \(Int(timeout / 60)) minutes. Try again, or choose a faster agent in Settings.")
        }
        let raw = String(decoding: result.stdout, as: UTF8.self)
        let streamed = streaming ? AgentStreamReader.final(raw) : nil
        guard result.status == 0, streamed?.isError != true else {
            let stderr = String(decoding: result.stderr, as: UTF8.self)
            let output = streamed?.text ?? raw
            if let service = SubscriptionService(agent: agent), SubscriptionService.looksSignedOut(stderr + "\n" + output) {
                throw BriefError.signedOut(service)
            }
            var detail = stderr
                .split(separator: "\n").map(String.init).filter { !$0.contains("hook") }.suffix(2).joined(separator: " ")
            if detail.isEmpty, streamed?.isError == true { detail = String(output.prefix(200)) }
            throw BriefError.agentFailed("\(agent.label) stopped with an error\(detail.isEmpty ? "." : ": " + detail)")
        }
        return streamed?.text ?? raw
    }

    /// The caller's deadline applies to API writers too (the session's own
    /// limit is only a ceiling).
    private static func runAPI(_ prompt: String, provider: BriefAPIProvider, key: String, model: String?, timeout: TimeInterval, transport: BriefTransport) async throws -> String {
        let request = BriefAPI.request(provider, key: key, prompt: prompt, model: model, timeout: timeout)
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch is CancellationError {
            throw IntegrationError.cancelled
        } catch let error as URLError where error.code == .cancelled {
            throw IntegrationError.cancelled
        } catch {
            throw BriefAPI.failure(provider, error: error, key: key, timeout: timeout)
        }
        guard (200..<300).contains(response.statusCode) else {
            throw BriefAPI.failure(provider, status: response.statusCode, body: data, key: key)
        }
        guard let text = BriefAPI.text(provider, from: data) else { throw BriefError.unreadable }
        return text
    }
}

/// Reads Claude Code's `--output-format stream-json` output as it arrives:
/// one JSON event per line, text in `content_block_delta` events, and the
/// whole reply in the closing `result` event.
public final class AgentStreamReader: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private var text = ""

    public init() {}

    /// Feeds raw stdout; returns the reply so far when it grew.
    public func feed(_ data: Data) -> String? {
        lock.lock(); defer { lock.unlock() }
        buffer.append(data)
        var grew = false
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            if let delta = Self.delta(in: line) {
                text += delta
                grew = true
            }
        }
        return grew ? text : nil
    }

    static func delta(in line: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              object["type"] as? String == "stream_event",
              let event = object["event"] as? [String: Any], event["type"] as? String == "content_block_delta",
              let delta = event["delta"] as? [String: Any], delta["type"] as? String == "text_delta" else { return nil }
        return delta["text"] as? String
    }

    /// The reply from the closing `result` event, or the joined deltas if the
    /// stream ended without one.
    public static func final(_ output: String) -> (text: String, isError: Bool) {
        var deltas = ""
        for line in output.split(whereSeparator: \.isNewline) {
            let data = Data(line.utf8)
            if let delta = delta(in: data) { deltas += delta; continue }
            if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], object["type"] as? String == "result" {
                let isError = object["is_error"] as? Bool ?? (object["subtype"] as? String != "success")
                return ((object["result"] as? String) ?? deltas, isError)
            }
        }
        return (deltas, false)
    }
}
