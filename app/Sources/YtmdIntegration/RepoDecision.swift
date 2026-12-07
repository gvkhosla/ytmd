import Foundation

public struct RepoDecision: Codable, Equatable {
    public let repo: URL
    public let video: String
    public let library: String
    public let question: String
    public let id: UUID
    public init(repo: URL, video: String, library: String, question: String, id: UUID) {
        self.repo = repo.standardizedFileURL.resolvingSymlinksInPath(); self.video = video
        self.library = library; self.question = question; self.id = id
    }
    public var note: URL { repo.appendingPathComponent(".ytmd/decisions/\(id.uuidString).md") }
    public var instruction: String { """

    Inspect the selected repository: \(AgentHandoff.shellQuote(repo.path)). The only authorized write is a new Markdown decision note at \(AgentHandoff.shellQuote(note.path)) and its parent directories within this repo. Never overwrite or follow symlinks. Do not change code. For the primary video use one actual passage start in seconds and a short verbatim substring from that passage. Cite a tracked file at HEAD and mention any working-tree differences. Use these exact single-line field labels, followed by your reasoning, coverage and smallest falsifiable test in Markdown:
    Verdict: Adopt OR Test OR Skip (choose one word)
    Seconds: <number>
    Quote: <verbatim words without quotation marks>
    File: <repo-relative file path>
    Commit: <full HEAD hash>
    Line: <positive line number>
    Recommendation: <one sentence answering the decision question>
    Code: <what this file does today>
    Test: <smallest test that could change this decision>
    If evidence is insufficient, explain why rather than inventing fields.
    """ }
    public func safeFile(_ relative: String) -> URL? {
        guard !relative.isEmpty, !relative.hasPrefix("/"), !relative.components(separatedBy: "/").contains("..") else { return nil }
        let file = repo.appendingPathComponent(relative).standardizedFileURL.resolvingSymlinksInPath()
        guard file.path.hasPrefix(repo.standardizedFileURL.resolvingSymlinksInPath().path + "/"), (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }; return file
    }
    public func read() -> String? {
        guard let url = safeFile(".ytmd/decisions/\(id.uuidString).md"), let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }; guard let data = try? handle.read(upToCount: 131073), data.count <= 131072 else { return nil }; return String(data: data, encoding: .utf8)
    }
    public static func field(_ key: String, in body: String) -> String? {
        body.components(separatedBy: .newlines).first { $0.hasPrefix(key + ": ") }.map { String($0.dropFirst(key.count + 2)).trimmingCharacters(in: .whitespaces) }
    }
}
