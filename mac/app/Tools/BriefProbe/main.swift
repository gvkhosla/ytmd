import Foundation
import YtmdIntegration

// usage: swift run BriefProbe VIDEO_ID [pi|claude|codex] [--save LIBRARY]
// Reads the saved transcript with the ytmd CLI, writes a brief, prints it.
let args = CommandLine.arguments
guard args.count >= 2 else { print("usage: BriefProbe VIDEO_ID [pi|claude|codex]"); exit(2) }
let agentChoice = args.count > 2 ? BriefAgent(rawValue: args[2]) : nil
let saveLibrary = args.firstIndex(of: "--save").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
guard let (agent, exe) = BriefAgent.resolve(preferred: agentChoice) else { print("no agent"); exit(1) }

struct Show: Decodable {
    struct C: Decodable { let start: Double; let title: String }
    struct P: Decodable { let start: Double; let text: String }
    let title: String; let channel: String?; let durationS: Double?; let chapters: [C]?; let passages: [P]
}
let env = CLIIntegration.environment()
guard let cli = CLIIntegration.findExecutable(environment: env) else { print("no ytmd cli"); exit(1) }
let r = try await CommandRunner.run(executable: cli, arguments: ["show", args[1], "--json"], environment: env, timeout: 30, outputLimit: 8_000_000)
let dec = JSONDecoder(); dec.keyDecodingStrategy = .convertFromSnakeCase
let raw = String(decoding: r.stdout, as: UTF8.self)
let show: Show
do { show = try dec.decode(Show.self, from: r.stdout) } catch { print(raw.prefix(600)); print(error); exit(1) }
let source = BriefSource(videoID: args[1], title: show.title, channel: show.channel ?? "", duration: show.durationS,
    chapters: (show.chapters ?? []).map { ($0.start, $0.title) }, passages: show.passages.map { .init(start: $0.start, text: $0.text) })
let t0 = Date()
let brief = try await BriefWriter.write(source: source, agent: agent, executable: exe)
let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]; enc.dateEncodingStrategy = .iso8601
print(String(decoding: try enc.encode(brief), as: UTF8.self))
print("verdict=\(brief.verdict?.rawValue ?? "none") minutes=\(brief.minutes.map(String.init) ?? "none") gist=\(brief.gist ?? "none")")
print("agent=\(agent.label) seconds=\(Int(Date().timeIntervalSince(t0))) verified=\(brief.verifiedCount)/\(brief.points.count) passages=\(source.passages.count)")

if let saveLibrary { try BriefStore(library: saveLibrary).save(brief); print("saved to \(saveLibrary)/briefs") }
