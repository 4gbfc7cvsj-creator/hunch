// `hunch-eval early-sweep`: Auto's early-line bars (`EarlyLineFloor`) over their whole range, without
// the typing replay.
//
// A bar only shows or hides a suggestion, and the search never looks at it (`ConfidenceFloor` checks the
// finished candidate), so the text at a moment is the same under every bar value. The sweep asks for one
// suggestion at each early-line moment with the early bars off (raises 0, mid-word floors -8), keeps its
// scores (first token at a word start, the average mid-word), and has judges score every shown text
// once. Any bar value is then a cutoff: `--report` turns the judged scores into a curve per bar
// (words 1-3 on the caret's line, word start and mid-word apart), the cut-off slices included.
//
//   hunch-eval early-sweep --model m.gguf [--split dev] [--settings s.json] [--per-kind 40] [--words 1,2,3]
//                          [--judges 3] [--seed 5] [--out dir]
//   hunch-eval early-sweep --report dir
//
// It leaves out what only the typing replay sees: how often suggestions show while typing, late ones,
// glances, and a hidden suggestion's next chance one letter later.
import Foundation
import HunchCore

struct SweepPoint { var score: Double; var accept: Double; var committed: Double; var none: Double }

struct SweepMoment: Codable {
    var id: Int
    var caseID: String
    var before: String
    var cut: Int
    /// Words on the caret's line (`TypedWords.onCurrentLine`, a half-typed word counts): which bar acts.
    var words: Int
    var midWord: Bool
    /// The suggestion with the early bars off; nil when even the ordinary bars (or other checks) hid it.
    var text: String?
    /// First token's log-prob (the word-start bar's score) and the average (the mid-word bar's).
    var first: Float?
    var mean: Float?
}

private let sweepEncoder: JSONEncoder = {
    let e = JSONEncoder()
    e.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
    return e
}()

private func sweepLine<T: Encodable>(_ value: T) throws -> String {
    String(decoding: try sweepEncoder.encode(value), as: UTF8.self)
}

func runEarlySweepCommand(_ args: [String]) async -> Int32 {
    let parsed = ParsedArgs(args, valueOptions: ["--model", "--split", "--cases-dir", "--settings", "--per-kind", "--words",
                                                 "--judges", "--seed", "--out", "--report", "--per-case"])
    do {
        if let dir = parsed.value("--report") {
            let dirs = parsed.values("--report")
            let md = try earlySweepReport(dirs: dirs)
            let name = dirs.count > 1 ? "sweep-report-combined.md" : "sweep-report.md"
            try md.write(toFile: dir + "/" + name, atomically: true, encoding: .utf8)
            printOut(md)
            return ExitCode.ok
        }
        guard let model = parsed.value("--model") else {
            printErr("usage: hunch-eval early-sweep --model m.gguf [--split dev] [--settings s.json] [--per-kind 40] "
                + "[--words 1,2,3] [--per-case 1] [--judges 3] [--seed 5] [--out dir] | --report dir")
            return ExitCode.usage
        }
        let split = parsed.value("--split") ?? "dev"
        guard let casesDir = await resolveCasesDir(parsed, command: "early-sweep") else { return ExitCode.failure }
        let casesPath = "\(casesDir)/cases-\(split).jsonl"
        let perKind = parsed.value("--per-kind").flatMap(Int.init) ?? 40
        let words = (parsed.value("--words") ?? "1,2,3").split(separator: ",").compactMap { Int($0) }.filter { (1...3).contains($0) }
        let judges = parsed.value("--judges").flatMap(Int.init) ?? 3
        // Cuts per case and kind (more moments from the same cases; spaced at least 3 characters apart).
        let perCase = max(1, parsed.value("--per-case").flatMap(Int.init) ?? 1)
        let seed = parsed.value("--seed").flatMap(UInt64.init) ?? 5
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
        let out = parsed.value("--out") ?? "eval/local/real-world/sweep/early-\(split)-\(stamp)"
        try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

        // The user's settings, frozen into the run; the profile as the suite builds it.
        let settingsPath = out + "/settings.json"
        if !FileManager.default.fileExists(atPath: settingsPath) {
            let source = parsed.value("--settings") ?? NSHomeDirectory() + "/Library/Application Support/Hunch/settings.json"
            guard let data = FileManager.default.contents(atPath: source) else { throw EvalError("cannot read settings \(source)") }
            try data.write(to: URL(fileURLWithPath: settingsPath))
        }
        let settings = try loadSettings(settingsPath)
        var profile = suiteLiveProfile(settings, off: [])
        if profile.learnedAsOf == true { profile.name += "-learned" }
        try JSONEncoder().encode(profile).write(to: URL(fileURLWithPath: out + "/profile.json"))
        let cases = try loadReplayCases(casesPath)

        // The moments: for each word and kind, one cut per case, up to `perKind`.
        var rng = SplitMix64(seed: seed)
        let eligible = cases.indices.filter { i in
            let c = cases[i]
            return c.surface != .code && c.text.contains(" ")
                && !c.text.unicodeScalars.contains { (0x3400...0x9FFF).contains($0.value) || (0xF900...0xFAFF).contains($0.value) }
        }
        var moments: [SweepMoment] = []
        for w in words {
            for midWord in [false, true] {
                var order = eligible
                for i in stride(from: order.count - 1, to: 0, by: -1) { order.swapAt(i, Int(rng.next() % UInt64(i + 1))) }
                var taken = 0
                for index in order where taken < perKind {
                    let c = cases[index]
                    let chars = Array(c.text)
                    let cuts = (1..<chars.count).filter { cut in
                        let last = chars[cut - 1]
                        guard midWord ? !last.isWhitespace && !chars[cut].isWhitespace : last == " " else { return false }
                        return TypedWords.onCurrentLine((c.prefix ?? "") + String(chars[..<cut]), surface: c.surface) == w
                    }
                    var options = cuts
                    for _ in 0..<perCase where !options.isEmpty && taken < perKind {
                        let cut = options[Int(rng.next() % UInt64(options.count))]
                        options.removeAll { abs($0 - cut) < 3 }
                        moments.append(SweepMoment(id: moments.count + 1, caseID: c.id, before: (c.prefix ?? "") + String(chars[..<cut]),
                                                   cut: cut, words: w, midWord: midWord))
                        taken += 1
                    }
                }
            }
        }
        struct Point: Encodable { var caseID: String; var cut: Int }
        try sweepEncoder.encode(moments.map { Point(caseID: $0.caseID, cut: $0.cut) })
            .write(to: URL(fileURLWithPath: out + "/points.json"))

        // One suggestion per moment, early bars off (Auto on, so the gate's one-word minimum applies).
        let probeDir = out + "/probe"
        if !FileManager.default.fileExists(atPath: probeDir + "/confidence.jsonl") {
            printErr("early-sweep: probing \(moments.count) moments")
            let args = ["replay", "--models", expandModel(model), "--cases", casesPath, "--profiles", out + "/profile.json",
                        "--settings", settingsPath, "--app-screen-tag", "src:repo", "--early-line", "0,0,0,-8,-8,-8",
                        "--points", out + "/points.json", "--out", probeDir]
            guard try runSelf(args, log: out + "/probe.log") == 0 else { throw EvalError("probe failed; see \(out)/probe.log") }
        }
        var probes: [String: BandProbe] = [:]
        for p in try readProbes(probeDir + "/confidence.jsonl") where p.kind == "probe" { probes[p.caseID + "\u{1}" + p.before] = p }
        for i in moments.indices {
            guard let p = probes[moments[i].caseID + "\u{1}" + moments[i].before] else { continue }
            if let t = p.shown, t.contains(where: { !$0.isWhitespace }) { moments[i].text = t }
            moments[i].first = p.confidence?.tokens.first?.lp
            moments[i].mean = p.confidence?.mean
        }
        try sweepEncoder.encode(moments).write(to: URL(fileURLWithPath: out + "/moments.json"))

        // Judge sets: every shown text, one candidate per moment, in a shuffled order per judge.
        let judging = out + "/judging"
        for sub in ["sets", "cands"] { try FileManager.default.createDirectory(atPath: "\(judging)/\(sub)", withIntermediateDirectories: true) }
        struct SetLine: Encodable { var moment: Int; var app: String; var place: String; var field: String; var on_screen: String; var typed_so_far: String; var meant: String }
        struct CandLine: Encodable { var moment: Int; var typed_so_far: String; var candidates: [String: String] }
        struct KeyEntry: Codable { var judge: Int; var moment: Int; var id: Int }
        let byCase = Dictionary(cases.map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x })
        let judged = moments.filter { $0.text != nil }
        var key: [KeyEntry] = []
        for judge in 1...max(1, judges) {
            var jr = SplitMix64(seed: seed &+ 300 &+ UInt64(judge))
            var order = judged
            for i in stride(from: order.count - 1, to: 0, by: -1) { order.swapAt(i, Int(jr.next() % UInt64(i + 1))) }
            var setLines: [String] = [], candLines: [String] = []
            for (slot, m) in order.enumerated() {
                let c = byCase[m.caseID]
                setLines.append(try sweepLine(SetLine(
                    moment: slot + 1, app: c?.app ?? c?.surface.rawValue ?? "", place: c?.windowTitle ?? c?.domain ?? "",
                    field: c?.fieldLabel ?? "", on_screen: String(ScreenMarker.strip(c?.screen ?? "").suffix(3000)),
                    typed_so_far: m.before, meant: c.map { meantText($0.text, from: m.cut) } ?? "")))
                candLines.append(try sweepLine(CandLine(moment: slot + 1, typed_so_far: m.before, candidates: ["A": m.text!])))
                key.append(KeyEntry(judge: judge, moment: slot + 1, id: m.id))
            }
            try (setLines.joined(separator: "\n") + "\n").write(toFile: "\(judging)/sets/set-\(judge).jsonl", atomically: true, encoding: .utf8)
            try (candLines.joined(separator: "\n") + "\n").write(toFile: "\(judging)/cands/cands-\(judge).jsonl", atomically: true, encoding: .utf8)
        }
        try sweepEncoder.encode(key).write(to: URL(fileURLWithPath: judging + "/key.json"))
        let writer = cases.filter { ($0.tags ?? []).contains("src:typing") || ($0.tags ?? []).contains("src:history") }.map(\.text).prefix(12)
        let about: [String: AnyEncodable] = ["about": AnyEncodable(settings.usePersonalInfo ? settings.aboutMe : ""),
                                             "samples": AnyEncodable(Array(writer))]
        try sweepEncoder.encode(about).write(to: URL(fileURLWithPath: judging + "/sets/writer.json"))
        var counts: [String: (all: Int, shown: Int)] = [:]
        for m in moments {
            let k = "word \(m.words) \(m.midWord ? "mid-word" : "word start")"
            counts[k, default: (0, 0)].all += 1
            if m.text != nil { counts[k, default: (0, 0)].shown += 1 }
        }
        printOut("early-sweep: \(judged.count) of \(moments.count) moments to judge in \(judging) ("
            + counts.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value.shown)/\($0.value.all)" }.joined(separator: ", ")
            + "). Start one Opus agent per set with STEP 1 of eval/judging/acceptance-prompt.md, then: hunch-eval early-sweep --report \(out)")
        return ExitCode.ok
    } catch {
        printErr("early-sweep: \(error)")
        return ExitCode.failure
    }
}

/// The curves: for each word and kind, what each bar value would show, and the judged value of the
/// slices each step cuts off.
func earlySweepReport(dirs: [String]) throws -> String {
    var moments: [SweepMoment] = []
    var sums: [Int: (accept: Double, committed: Double, none: Double, n: Double)] = [:]
    var judgesRead = 0
    var base = -1.5
    var seen: [String: Int] = [:]
    struct KeyEntry: Codable { var judge: Int; var moment: Int; var id: Int }
    struct Score: Decodable { var moment: Int; var label: String; var accept: Int; var committed: Int? }
    for (runIndex, dir) in dirs.enumerated() {
        guard let md = FileManager.default.contents(atPath: dir + "/moments.json"),
              let kd = FileManager.default.contents(atPath: dir + "/judging/key.json") else { throw EvalError("no moments/key in \(dir)") }
        // Ids made unique across runs.
        let offset = runIndex * 1_000_000
        // A moment probed in more than one run (same case and cut) counts once; its judges' scores pool.
        var alias: [Int: Int] = [:]
        for m in try JSONDecoder().decode([SweepMoment].self, from: md) {
            // Pooled only when the runs showed the same suggestion (code-review-3 P2-18): a run with another
            // model or settings gets its own moment.
            let k = m.caseID + "\u{1}" + m.before + "\u{1}" + (m.text ?? "")
            if let first = seen[k] { alias[m.id + offset] = first; continue }
            var m = m
            m.id += offset
            seen[k] = m.id
            alias[m.id] = m.id
            moments.append(m)
        }
        let key = try JSONDecoder().decode([KeyEntry].self, from: kd).map { e in
            var e = e
            e.id = (alias[e.id + offset] ?? e.id + offset) - offset
            return e
        }
        let settings = try loadSettings(dir + "/settings.json")
        let runBase = Double(settings.suggestionConfidence.wordStartMinFirstLogProb ?? -1.5)
        if runIndex > 0, runBase != base {
            throw EvalError("\(dir) has another word-start bar (\(runBase) vs \(base)): report those runs apart")
        }
        base = runBase
        // Per moment: the judges' mean words taken, committed words, and share taking nothing.
        var read = 0
        for judge in 1...20 {
            guard let text = try? String(contentsOfFile: "\(dir)/judging/accept-\(judge).jsonl", encoding: .utf8) else { continue }
            read += 1
            let ids = Dictionary(key.filter { $0.judge == judge }.map { ($0.moment, $0.id + offset) }, uniquingKeysWith: { x, _ in x })
            for line in text.split(separator: "\n") {
                guard let s = try? JSONDecoder().decode(Score.self, from: Data(line.utf8)), let id = ids[s.moment] else { continue }
                var v = sums[id] ?? (0, 0, 0, 0)
                v.accept += Double(s.accept)
                v.committed += Double(min(s.committed ?? 0, s.accept))
                v.none += s.accept == 0 ? 1 : 0
                v.n += 1
                sums[id] = v
            }
        }
        guard read > 0 else { throw EvalError("no judge scores in \(dir)/judging") }
        judgesRead = max(judgesRead, read)
    }
    let current = EarlyLineTuning()
    let dir = dirs.joined(separator: "`, `")

    var md2 = "# Early-line bar sweep\n\n"
    md2 += "Run `\(dir)`, \(judgesRead) judges, \(moments.count) moments (\(moments.filter { $0.text != nil }.count) with a suggestion "
        + "under the ordinary bars). Each row is a bar value: what it would show, per 100 moments of that kind. "
        + "\"Taken\" = judges' mean words taken with Tab; \"unused\" = shown with no word taken; \"precision\" = share of the shown ones with at least one word taken. "
        + "The slice columns are the suggestions between this bar and the next stricter one: what moving one step stricter hides.\n\n"
        + "Word-start bars are base \(String(format: "%.2f", base)) (Suggestion confidence) + raise. "
        + "Current defaults: raises \(current.raise1)/\(current.raise2)/\(current.raise3), mid-word \(current.midWord1)/\(current.midWord2)/\(current.midWord3).\n"

    let raises: [Double] = stride(from: 0.0, through: 2.0, by: 0.25).map { $0 } + [0.35, 0.95, 1.45]
    let floors: [Double] = [-8, -6, -5, -4.5, -4, -3.5, -3, -2.5, -2, -1.75, -1.5, -1.25, -1, -0.75, -0.5, -0.25]
    for w in 1...3 {
        for midWord in [false, true] {
            let group = moments.filter { $0.words == w && $0.midWord == midWord }
            guard !group.isEmpty else { continue }
            let n = Double(group.count)
            let candidates: [SweepPoint] = group.compactMap { m in
                guard m.text != nil, let v = sums[m.id], v.n > 0, let s = midWord ? m.mean : m.first else { return nil }
                return SweepPoint(score: Double(s), accept: v.accept / v.n, committed: v.committed / v.n, none: v.none / v.n)
            }
            let currentValue: Double = midWord ? [current.midWord1, current.midWord2, current.midWord3][w - 1]
                : [current.raise1, current.raise2, current.raise3][w - 1]
            let values: [Double] = (midWord ? floors : raises).sorted()
            md2 += "\n## Word \(w), \(midWord ? "mid-word (average bar)" : "word start (first-token bar)")\n\n"
            md2 += "\(group.count) moments, \(candidates.count) with a judged suggestion.\n\n"
            md2 += "| \(midWord ? "bar" : "raise (bar)") | shown | taken | committed | unused | precision [95% CI] | slice to next: n | taken each | unused share |\n"
            md2 += "|---|---|---|---|---|---|---|---|---|\n"
            func per100(_ x: Double) -> String { String(format: "%.1f", 100 * x / n) }
            func mean(_ xs: [Double]) -> String { xs.isEmpty ? "–" : String(format: "%.2f", xs.reduce(0, +) / Double(xs.count)) }
            for (i, value) in values.enumerated() {
                let bar: Double = midWord ? value : base + value
                let next: Double = i + 1 < values.count ? (midWord ? values[i + 1] : base + values[i + 1]) : .infinity
                let shown = candidates.filter { $0.score >= bar }
                let slice = shown.filter { $0.score < next }
                var label = midWord ? String(format: "%.2f", value) : String(format: "%.2f (%.2f)", value, bar)
                if abs(value - currentValue) < 0.001 { label += " ◀ current" }
                let taken = shown.map { $0.accept }.reduce(0, +)
                let committed = shown.map { $0.committed }.reduce(0, +)
                let unused = shown.map { $0.none }.reduce(0, +)
                md2 += "| \(label) | \(per100(Double(shown.count))) | \(per100(taken)) | \(per100(committed)) | \(per100(unused)) | \(precisionCI(shown.map { $0.none })) | "
                md2 += "\(slice.count) | \(mean(slice.map { $0.accept })) | \(mean(slice.map { $0.none })) |\n"
            }
        }
    }
    return md2
}

/// Share of shown suggestions with at least one word taken, with a bootstrap 95 % interval over moments.
private func precisionCI(_ none: [Double]) -> String {
    guard !none.isEmpty else { return "–" }
    let point = 1 - none.reduce(0, +) / Double(none.count)
    var rng = SplitMix64(seed: 11)
    var draws: [Double] = []
    for _ in 0..<2000 {
        var total = 0.0
        for _ in none.indices { total += none[Int(rng.next() % UInt64(none.count))] }
        draws.append(1 - total / Double(none.count))
    }
    draws.sort()
    return String(format: "%.2f [%.2f, %.2f]", point, draws[50], draws[1949])
}
