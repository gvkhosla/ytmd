import Foundation
import CYtmd

/// One blocking JSON request per call into the Rust engine.
///
/// The engine is a static library: no helper process, no network, no state of
/// its own. Work runs on a concurrent queue so a slow import never blocks the
/// main thread or another request: four saves, a list and a search can run at
/// once. Each call opens its own SQLite connection (busy timeout 30 s).
final class Engine: @unchecked Sendable {
    static let shared = Engine()

    private let queue = DispatchQueue(label: "com.geetkhosla.ytmd.engine", qos: .userInitiated, attributes: .concurrent)

    func call<Payload: Decodable>(_ request: [String: Any]) async throws -> Payload {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    continuation.resume(returning: try Engine.callSync(request))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    static func callSync<Payload: Decodable>(_ request: [String: Any]) throws -> Payload {
        let data = try JSONSerialization.data(withJSONObject: request)
        guard let json = String(data: data, encoding: .utf8) else {
            throw EngineErrorBody(code: "usage", message: "Could not encode the request.", next: nil)
        }
        let responseText: String = json.withCString { pointer in
            guard let raw = ytmd_call(pointer) else { return "" }
            defer { ytmd_free(raw) }
            return String(cString: raw)
        }
        guard let responseData = responseText.data(using: .utf8) else {
            throw EngineErrorBody(code: "internal", message: "The engine returned unreadable data.", next: nil)
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do {
            let envelope = try decoder.decode(EngineEnvelope<Payload>.self, from: responseData)
            if envelope.ok, let payload = envelope.data {
                return payload
            }
            throw envelope.error ?? EngineErrorBody(code: "internal", message: "The engine reported no result.", next: nil)
        } catch let error as EngineErrorBody {
            throw error
        } catch {
            throw EngineErrorBody(
                code: "internal",
                message: "The engine response did not match the expected shape: \(error.localizedDescription)",
                next: nil
            )
        }
    }

    /// Engine version, read once from the static library.
    static var version: String {
        guard let pointer = ytmd_version() else { return "unknown" }
        return String(cString: pointer)
    }
}

// MARK: - Requests

/// A single request document. Optional values are omitted rather than sent as
/// null, so the engine's own defaults apply.
struct EngineRequest {
    var command: String
    var fields: [String: Any] = [:]

    init(_ command: String) {
        self.command = command
    }

    func with(_ key: String, _ value: Any?) -> EngineRequest {
        var copy = self
        if let value {
            copy.fields[key] = value
        }
        return copy
    }

    var document: [String: Any] {
        var document = fields
        document["cmd"] = command
        return document
    }
}
