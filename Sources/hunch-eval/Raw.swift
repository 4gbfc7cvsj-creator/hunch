// raw: send hand-written prompts straight to a model and print what it writes (probing a small model's limits).
import Foundation
import HunchCore
import HunchDecode
import HunchLlama
import HunchPrompt

/// One probe: the user turn's text, the start of the model's reply (the writer's typed text), and a token cap.
private func control(_ t: String) -> PromptSegment { PromptSegment(text: t, kind: .control, stability: .stable) }
private func content(_ t: String) -> PromptSegment { PromptSegment(text: t, kind: .content, stability: .perKeystroke) }

private struct RawProbe: Decodable {
    var id: String
    var user: String
    var prefill: String
    var max: Int?
    /// Keep going past newlines (general tasks: lists, summaries); stops only at end of generation or the cap.
    var multiline: Bool?
    /// Earlier turns, alternating user and model, before `user` (multi-turn probes).
    var turns: [String]?
}

/// `hunch-eval raw --model <gguf> --probes <file.jsonl> [--max 24] [--top 5]`: each probe is framed as
/// [bos] user-open + user + turn-close + model-open + prefill, decoded greedily until end of generation, a newline
/// or the cap. Prints the continuation and the top first tokens with their log-probs.
func runRawCommand(_ args: [String]) async -> Int32 {
    let parsed = ParsedArgs(args, valueOptions: ["--model", "--probes", "--max", "--top"])
    guard let path = parsed.value("--model").map(expandModel), let probesPath = parsed.value("--probes") else {
        printErr("usage: hunch-eval raw --model <gguf> --probes <file.jsonl> [--max 24] [--top 5]")
        return ExitCode.usage
    }
    let defaultMax = Int(parsed.value("--max") ?? "24") ?? 24
    let topK = Int(parsed.value("--top") ?? "5") ?? 5
    guard let data = FileManager.default.contents(atPath: probesPath),
          let text = String(data: data, encoding: .utf8) else {
        printErr("can't read \(probesPath)")
        return ExitCode.failure
    }
    var probes: [RawProbe] = []
    for line in text.split(separator: "\n") where !line.trimmingCharacters(in: .whitespaces).isEmpty {
        do { probes.append(try JSONDecoder().decode(RawProbe.self, from: Data(line.utf8))) } catch {
            printErr("bad probe line: \(line.prefix(80)) (\(error))")
            return ExitCode.failure
        }
    }
    let entry = makeEntry(path: path)
    let host = LlamaModelHost(profileDetector: DefaultModelProfileDetector())
    await host.load(entry, options: evalRuntimeOptions)
    guard case .ready(_, let profile) = await host.state(), let markers = profile.markers else {
        printErr("load failed or no chat markers: \(await host.state())")
        return ExitCode.failure
    }
    let counter = RequestCounter()
    for probe in probes {
        do {
            let result = try await host.withSession(counter.next()) { s -> (String, String) in
                var segs: [PromptSegment] = []
                for (i, turn) in (probe.turns ?? []).enumerated() {
                    segs += [control(i % 2 == 0 ? markers.userOpen : markers.assistantOpen), content(turn),
                             control(markers.turnClose)]
                }
                segs += [control(markers.userOpen), content(probe.user), control(markers.turnClose),
                         control(markers.assistantOpen)]
                if let off = markers.reasoningOff { segs.append(control(off)) }
                segs.append(content(probe.prefill))
                let tokens = try s.tokenize(segs, addBOS: profile.addsBOS)
                _ = try s.syncPrompt(tokens, plan: ReusePlan(action: .coldPrefill, tokensToDecode: 0))
                let vocab = s.vocabulary
                func piece(_ id: TokenID) -> String { String(decoding: Array(vocab.bytes(id)), as: UTF8.self) }
                var lp: [Float] = []
                var out = ""
                var top = ""
                for i in 0..<(probe.max ?? defaultMax) {
                    try s.logProbs(.primary, into: &lp)
                    let order = lp.indices.sorted { lp[$0] > lp[$1] }
                    if i == 0 {
                        top = order.prefix(topK).map { "\(String(reflecting: piece(TokenID($0)))) \(String(format: "%.2f", lp[$0]))" }
                            .joined(separator: " | ")
                    }
                    let best = TokenID(order[0])
                    if vocab.traits(best).contains(.endOfGeneration) { out += "⏹"; break }
                    let p = piece(best)
                    if p.contains("\n"), probe.multiline != true { out += "⏎"; break }
                    out += p
                    try s.step([(.primary, best)])
                }
                return (out, top)
            }
            print("[\(probe.id)] …\(probe.prefill.suffix(50))")
            print("  → \(String(reflecting: result.0))")
            print("  first: \(result.1)")
            fflush(stdout)
        } catch {
            print("[\(probe.id)] error: \(error)")
        }
    }
    await host.unload()
    return ExitCode.ok
}
