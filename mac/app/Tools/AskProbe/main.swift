import Foundation
import YtmdIntegration

// usage: swift run AskProbe VIDEO_ID "QUESTION" [pi|claude|codex]
// Reads the saved transcript with the ytmd CLI, picks passages like the app
// (whole transcript, or CLI search hits for long videos), asks, and prints the
// checked answer with its citations and timing.
let args = CommandLine.arguments
guard args.count >= 3 else { print("usage: AskProbe VIDEO_ID \"QUESTION\" [pi|claude|codex]"); exit(2) }
let (videoID, question) = (args[1], args[2])
let agentChoice = args.count > 3 ? BriefAgent(rawValue: args[3]) : nil
guard let (agent, exe) = BriefAgent.resolve(preferred: agentChoice) else { print("no agent"); exit(1) }

struct Show: Decodable {
    struct C: Decodable { let start: Double; let title: String }
    struct P: Decodable { let start: Double; let text: String }
    let title: String; let channel: String?; let durationS: Double?; let chapters: [C]?; let passages: [P]
}
struct Hit: Decodable { let start: Double }
let env = CLIIntegration.environment()
guard let cli = CLIIntegration.findExecutable(environment: env) else { print("no ytmd cli"); exit(1) }
let dec = JSONDecoder(); dec.keyDecodingStrategy = .convertFromSnakeCase
let shown = try await CommandRunner.run(executable: cli, arguments: ["show", videoID, "--json"], environment: env, timeout: 30, outputLimit: 8_000_000)
let show = try dec.decode(Show.self, from: shown.stdout)
let source = BriefSource(videoID: videoID, title: show.title, channel: show.channel ?? "", duration: show.durationS,
    chapters: (show.chapters ?? []).map { ($0.start, $0.title) }, passages: show.passages.map { .init(start: $0.start, text: $0.text) })

let t0 = Date()
var hits: [Double] = []
if !AskWriter.fitsWhole(source), !AskWriter.searchTerms(question).isEmpty {
    let found = try await CommandRunner.run(executable: cli, arguments: ["search"] + AskWriter.searchTerms(question) + ["--video", videoID, "--match", "any", "-n", "24", "--json"], environment: env, timeout: 30)
    hits = ((try? dec.decode([Hit].self, from: found.stdout)) ?? []).map(\.start)
}
let context = AskWriter.context(for: source, hits: hits)
let prompt = AskWriter.prompt(question: question, source: source, context: context)
print("video=\(show.title) passages=\(source.passages.count) sent=\(context.passages.count) retrieved=\(context.retrieved) promptChars=\(prompt.count) hits=\(hits.count)")
final class Clock: @unchecked Sendable { var first: Double? }
let clock = Clock()
let answer = try await AskWriter.ask(question, source: source, context: context, with: .agent(agent, executable: exe)) { _ in
    if clock.first == nil { clock.first = Date().timeIntervalSince(t0) }
}
print("\nQ: \(question)\nA: \(answer.text)\ncovered=\(answer.covered)")
for c in answer.citations { print("  [\(AskWriter.timestamp(c.seconds))] \(c.verified ? "verified" : "paraphrased"): \"\(c.quote)\"") }
print("\nagent=\(agent.label) seconds=\(String(format: "%.1f", Date().timeIntervalSince(t0))) firstText=\(clock.first.map { String(format: "%.1f", $0) } ?? "n/a") verified=\(answer.citations.filter(\.verified).count)/\(answer.citations.count)")
