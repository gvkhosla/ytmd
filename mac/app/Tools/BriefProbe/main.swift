import Foundation
import YtmdIntegration

// usage: swift run BriefProbe VIDEO_ID [pi|claude|codex] [--save LIBRARY]
//          [--style quick|takeaways|deep|learn] [--length short|normal|detailed] [--care "TEXT"] [--prompt]
// Reads the saved transcript with the ytmd CLI, writes a brief, prints it.
// --prompt prints the prompt and exits without running an agent.
let args = CommandLine.arguments
let usage = "usage: BriefProbe VIDEO_ID [pi|claude|codex] [--save LIBRARY] [--style quick|takeaways|deep|learn] [--length short|normal|detailed] [--care TEXT] [--prompt]"
guard args.count >= 2 else { print(usage); exit(2) }
func option(_ name: String) -> String? { args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
let agentChoice = args.count > 2 ? BriefAgent(rawValue: args[2]) : nil
let saveLibrary = option("--save")
guard option("--style").map({ BriefStyle.Preset(rawValue: $0) != nil }) ?? true,
      option("--length").map({ BriefStyle.Length(rawValue: $0) != nil }) ?? true else { print(usage); exit(2) }
let style = BriefStyle(
    preset: option("--style").flatMap(BriefStyle.Preset.init(rawValue:)) ?? BriefStyle.default.preset,
    length: option("--length").flatMap(BriefStyle.Length.init(rawValue:)) ?? BriefStyle.default.length,
    careAbout: option("--care") ?? ""
)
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
if args.contains("--prompt") { print(BriefWriter.prompt(for: source, style: style).prompt); exit(0) }
let t0 = Date()
let brief = try await BriefWriter.write(source: source, agent: agent, executable: exe, style: style)
let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]; enc.dateEncodingStrategy = .iso8601
print(String(decoding: try enc.encode(brief), as: UTF8.self))
print("verdict=\(brief.verdict?.rawValue ?? "none") minutes=\(brief.minutes.map(String.init) ?? "none") gist=\(brief.gist ?? "none")")
print("style=\(style.label) care=\(style.careAbout.isEmpty ? "none" : style.careAbout) words(summary)=\(brief.summary.split(separator: " ").count) points=\(brief.points.count)")
print("agent=\(agent.label) seconds=\(Int(Date().timeIntervalSince(t0))) verified=\(brief.verifiedCount)/\(brief.points.count) passages=\(source.passages.count)")

if let saveLibrary { try BriefStore(library: saveLibrary).save(brief); print("saved to \(saveLibrary)/briefs") }
