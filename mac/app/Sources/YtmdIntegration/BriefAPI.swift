import Foundation
import Security

/// Model APIs that can write a brief for people without a coding agent. The
/// prompt and the parse/verify path are the same as for agents; only the
/// transport differs.
public enum BriefAPIProvider: String, CaseIterable, Identifiable, Sendable, Codable {
    case anthropic, openai

    public var id: String { rawValue }

    /// The vendor name, used in sentences such as "sent to Anthropic".
    public var vendor: String {
        switch self {
        case .anthropic: return "Anthropic"
        case .openai: return "OpenAI"
        }
    }

    /// Shown in the Settings picker.
    public var choiceLabel: String { "\(vendor) API key" }

    /// Shown while writing and stored on the brief as its writer.
    public var label: String { "\(vendor) API" }

    /// Change these to move every API brief to a newer model.
    public var defaultModel: String {
        switch self {
        case .anthropic: return "claude-sonnet-5-5"
        case .openai: return "gpt-6.2-sol"
        }
    }

    public var endpoint: URL {
        switch self {
        case .anthropic: return URL(string: "https://api.anthropic.com/v1/messages")!
        case .openai: return URL(string: "https://api.openai.com/v1/chat/completions")!
        }
    }

    /// Output cap. A brief is about 1,500 tokens; OpenAI's reasoning models
    /// count their hidden reasoning against the same cap, so it is larger.
    public var maxOutputTokens: Int {
        switch self {
        case .anthropic: return 4_096
        case .openai: return 16_000
        }
    }
}

/// Sends one HTTP request. `URLSessionBriefTransport` in the app; a fake in checks.
public protocol BriefTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// An ephemeral session: no cookies, cache, or credential storage that could
/// keep the key or the captions on disk.
public struct URLSessionBriefTransport: BriefTransport {
    /// One session for every brief; sessions are never invalidated, so making
    /// one per request would leak.
    public static let shared = URLSessionBriefTransport()

    private let session: URLSession

    public init(timeout: TimeInterval = BriefAPI.timeout) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        session = URLSession(configuration: configuration)
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}

public enum BriefAPI {
    /// Seconds before a request is abandoned.
    public static let timeout: TimeInterval = 180

    /// The HTTP request for one brief. The key goes only into a header.
    public static func request(_ provider: BriefAPIProvider, key: String, prompt: String, model: String? = nil, timeout: TimeInterval = BriefAPI.timeout) -> URLRequest {
        var request = URLRequest(url: provider.endpoint, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let model = model ?? provider.defaultModel
        let message: [String: Any] = ["role": "user", "content": prompt]
        let body: [String: Any]
        switch provider {
        case .anthropic:
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            body = ["model": model, "max_tokens": provider.maxOutputTokens, "messages": [message]]
        case .openai:
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            body = ["model": model, "max_completion_tokens": provider.maxOutputTokens, "messages": [message]]
        }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    /// The model's text from a successful response, or nil if there is none.
    public static func text(_ provider: BriefAPIProvider, from data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let text: String
        switch provider {
        case .anthropic:
            let blocks = object["content"] as? [[String: Any]] ?? []
            text = blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
        case .openai:
            let choices = object["choices"] as? [[String: Any]] ?? []
            text = ((choices.first?["message"] as? [String: Any])?["content"] as? String) ?? ""
        }
        return text.isEmpty ? nil : text
    }

    /// Plain words for a failed response. The key is never included, even if
    /// the provider echoes it back.
    public static func failure(_ provider: BriefAPIProvider, status: Int, body: Data, key: String) -> BriefError {
        let message: String
        switch status {
        case 401, 403:
            message = "\(provider.vendor) rejected the API key. Paste a new one in Settings → Briefs."
        case 429:
            message = "\(provider.vendor) says the key is over its rate limit or out of credit. Wait a minute and try again, or check your \(provider.vendor) account."
        case 500...599:
            message = "\(provider.vendor) is having trouble (HTTP \(status)). Try again in a few minutes."
        default:
            let detail = ((try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["error"] as? [String: Any])?["message"] as? String
            // Redact before clipping: a clipped key no longer matches `redact`.
            message = "\(provider.vendor) refused the request (HTTP \(status))"
                + (detail.map { ": \(String(redact($0, key: key).prefix(200)))" } ?? ".")
        }
        return .agentFailed(redact(message, key: key))
    }

    /// Plain words for a request that never got a response.
    public static func failure(_ provider: BriefAPIProvider, error: Error, key: String, timeout: TimeInterval = BriefAPI.timeout) -> BriefError {
        let host = provider.endpoint.host ?? provider.vendor
        let message: String
        switch (error as? URLError)?.code {
        case .timedOut?:
            message = "\(provider.vendor) took longer than \(Self.duration(timeout)). Try again."
        case .notConnectedToInternet?, .networkConnectionLost?, .cannotFindHost?, .cannotConnectToHost?, .dnsLookupFailed?:
            message = "Couldn’t reach \(host). Check your internet connection and try again."
        default:
            message = "Couldn’t reach \(host): \(error.localizedDescription)"
        }
        return .agentFailed(redact(message, key: key))
    }

    /// "3 minutes", "45 seconds".
    static func duration(_ seconds: TimeInterval) -> String {
        seconds >= 120 ? "\(Int(seconds / 60)) minutes" : "\(Int(seconds.rounded())) seconds"
    }

    static func redact(_ text: String, key: String) -> String {
        key.isEmpty ? text : text.replacingOccurrences(of: key, with: "•••")
    }
}

extension BriefWriter {
    /// Writes a brief through a model API with the same prompt and checks as
    /// an agent.
    public static func write(source: BriefSource, provider: BriefAPIProvider, key: String, model: String? = nil, style: BriefStyle = .default, transport: BriefTransport = URLSessionBriefTransport.shared, checking: (@Sendable () async -> Void)? = nil) async throws -> Brief {
        try await write(source: source, with: .api(provider, key: key, model: model), style: style, transport: transport, checking: checking)
    }
}

/// API keys live in the login Keychain as generic passwords under service
/// "ytmd", one per provider. Never in preferences or files.
public enum APIKeyStore {
    public static let service = "ytmd"

    private static func query(_ provider: BriefAPIProvider) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "\(provider.rawValue)-api-key",
        ]
    }

    /// Whether a key is saved, without reading the secret itself.
    public static func hasKey(_ provider: BriefAPIProvider) -> Bool {
        var query = query(provider)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    /// Why a saved key couldn't be read. A denied Keychain prompt and a key
    /// removed outside the app both end here, never as a silent no-op.
    public struct ReadError: Error, LocalizedError, Equatable {
        public let provider: BriefAPIProvider
        public let status: OSStatus

        public init(provider: BriefAPIProvider, status: OSStatus) {
            self.provider = provider
            self.status = status
        }

        /// The item is gone, so the app should stop saying a key is saved.
        public var isMissing: Bool { status == errSecItemNotFound }

        public var errorDescription: String? {
            "ytmd couldn’t read the \(provider.vendor) key from the Keychain. Allow access when macOS asks, or paste the key again in Settings → Briefs."
        }
    }

    /// Reads the secret. Can show the macOS Keychain prompt (after an app
    /// update changes its signature), so never call it on the main thread.
    public static func readKey(_ provider: BriefAPIProvider) throws -> String {
        var query = query(provider)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { throw ReadError(provider: provider, status: status) }
        guard let data = result as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty else {
            throw ReadError(provider: provider, status: errSecItemNotFound)
        }
        return key
    }

    public static func save(_ key: String, for provider: BriefAPIProvider) throws {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        // Update in place first, add only if there is none: deleting before
        // adding would lose the old key whenever the add then fails.
        let value = [kSecValueData as String: Data(key.utf8)] as CFDictionary
        var status = SecItemUpdate(query(provider) as CFDictionary, value)
        if status == errSecItemNotFound {
            var item = query(provider)
            item[kSecValueData as String] = Data(key.utf8)
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
            item[kSecAttrLabel as String] = "ytmd \(provider.choiceLabel)"
            status = SecItemAdd(item as CFDictionary, nil)
            // Another save raced us between the update and the add.
            if status == errSecDuplicateItem { status = SecItemUpdate(query(provider) as CFDictionary, value) }
        }
        guard status == errSecSuccess else {
            throw BriefError.agentFailed("Couldn’t save the key to the Keychain (error \(status)).")
        }
    }

    /// Deletes the key; an already-missing key counts as removed. Throws if
    /// macOS refuses, so Settings never shows a key as gone while it remains.
    public static func remove(_ provider: BriefAPIProvider) throws {
        let status = SecItemDelete(query(provider) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw BriefError.agentFailed("Couldn’t remove the key from the Keychain (error \(status)).")
        }
    }
}

/// What the user picked in Settings → Briefs, stored as a string: "" for
/// Automatic, an agent's raw value, or a provider's raw value.
public enum BriefWriterChoice: Hashable, Sendable {
    case automatic
    case agent(BriefAgent)
    case api(BriefAPIProvider)

    public init(_ stored: String) {
        if let agent = BriefAgent(rawValue: stored) { self = .agent(agent) }
        else if let provider = BriefAPIProvider(rawValue: stored) { self = .api(provider) }
        else { self = .automatic }
    }

    public var stored: String {
        switch self {
        case .automatic: return ""
        case .agent(let agent): return agent.rawValue
        case .api(let provider): return provider.rawValue
        }
    }
}

/// The writer a brief will actually use.
public enum BriefBackend: Equatable, Sendable {
    case agent(BriefAgent, executable: String)
    case api(BriefAPIProvider)

    /// The name shown in the app: "ChatGPT" and "Claude" for the
    /// subscription CLIs, otherwise the agent or API.
    public var label: String {
        switch self {
        case .agent(let agent, _): return SubscriptionService(agent: agent)?.name ?? agent.label
        case .api(let provider): return provider.label
        }
    }

    /// Automatic order: a CLI signed in with a ChatGPT or Claude subscription
    /// (ChatGPT first), then any other installed agent not known to be signed
    /// out (Pi, or a CLI signed in with an API key or not yet checked), then a
    /// saved API key (Anthropic before OpenAI). An explicit choice is used only
    /// if available. `status` is the cached sign-in check; nil means unchecked.
    public static func resolve(_ choice: BriefWriterChoice, environment: [String: String] = BriefAgent.environment(), hasKey: (BriefAPIProvider) -> Bool = APIKeyStore.hasKey, status: (SubscriptionService) -> SubscriptionStatus? = { _ in nil }) -> BriefBackend? {
        switch choice {
        case .agent(let agent):
            return BriefAgent.resolve(preferred: agent, environment: environment).map { .agent($0.0, executable: $0.1) }
        case .api(let provider):
            return hasKey(provider) ? .api(provider) : nil
        case .automatic:
            for service in SubscriptionService.allCases where status(service)?.isSubscription == true {
                if let path = service.agent.executable(environment: environment) { return .agent(service.agent, executable: path) }
            }
            for agent in BriefAgent.allCases {
                if let service = SubscriptionService(agent: agent), status(service)?.isUnavailable == true { continue }
                if let path = agent.executable(environment: environment) { return .agent(agent, executable: path) }
            }
            return BriefAPIProvider.allCases.first(where: hasKey).map { .api($0) }
        }
    }
}
