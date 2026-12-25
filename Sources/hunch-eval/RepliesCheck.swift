// `replies-check`: suggested replies at an empty field as a scored tier with automatic checks.
//
// Each moment (a screen, the app and window it was read in, what the writer really sent when known, and
// hand-written expectations) goes through the app's suggested-replies path exactly as `write` runs a
// replies case (WriteRequest.replies → LocalWriter → SuggestedReplies.parse → ReplyScoring.keep). Every
// reply shown is then checked for the three failures seen in real use:
//   script: the reply is in another language/script than the thread (or the wrong Han variant);
//   side:   the reply is written as the other person (parrots their message, copies the screen, uses a
//           phrase only they would say, or answers when the writer spoke last);
//   meta:   instructions or labels leaked into the reply ("Them:", "Here are the suggested replies", ...).
// Decoding is greedy, so a run is deterministic: each moment runs once whatever `--runs` says.
import Foundation
import HunchCore
import HunchEngine
import HunchLlama
import HunchModels
import HunchPolicy
import HunchPrompt
import HunchText

// MARK: - Moments

struct MomentExpect: Codable, Equatable {
    /// "han" or "latin": the script the replies must be in. Default: the newest other-side line's script.
    var script: String?
    /// "traditional" or "simplified": the Han variant the replies must use (only checked when given).
    var hanVariant: String?
    /// Substrings only the other person would say (case-insensitive).
    var wrongSide: [String]?
    /// Whether a bubble should show. nil: yes, unless the writer spoke last.
    var shouldReply: Bool?
}

struct Moment: Codable, Equatable {
    var id: String
    var source: String
    var app: String?
    var surface: String?
    var screen: String
    var windowTitle: String?
    /// The writer's own Han script for this moment ("traditional" / "simplified"), overriding `--han`:
    /// replies follow the writer's input method, not the thread (the user's rule, 2026-11-27).
    var writerHan: String?
    var about: String?
    var length: String?
    var screenTokens: Int?
    /// What the writer really sent, when known.
    var real: String?
    var expect: MomentExpect
    /// The screen is already the app's pipeline output ("Me:"/"Them:" labels; `reply-moments`), so it
    /// goes to the model as is instead of through `pipelineScreen` again.
    var framed: Bool?

    private struct Raw: Decodable {
        var id: String
        var source: String?
        var app: String?
        var surface: String?
        var screen: String?
        var windowTitle: String?
        var writerHan: String?
        var about: String?
        var length: String?
        var screenTokens: Int?
        var real: String?
        var expect: MomentExpect?
        var framed: Bool?
        // write-case fields, so a replies case file works as a moments file
        var text: String?
        var minReplies: Int?
        var traditional: Bool?
    }

    /// Reads a moment line, or a `write` replies case (screen, minReplies, traditional) as a moment.
    static func decode(line: String, file: String) throws -> Moment {
        let raw = try JSONDecoder().decode(Raw.self, from: Data(line.utf8))
        guard let screen = raw.screen else { throw EvalError("moment \(raw.id): no screen") }
        var expect = raw.expect ?? MomentExpect()
        if raw.expect == nil {
            if raw.minReplies == 0 { expect.shouldReply = false }
            if raw.traditional == true { expect.script = "han"; expect.hanVariant = "traditional" }
        }
        return Moment(id: raw.id, source: raw.source ?? file, app: raw.app, surface: raw.surface, screen: screen,
                      windowTitle: raw.windowTitle, writerHan: raw.writerHan, about: raw.about, length: raw.length, screenTokens: raw.screenTokens,
                      real: raw.real ?? raw.text, expect: expect, framed: raw.framed)
    }
}

func loadMoments(paths: [String]) throws -> [Moment] {
    var out: [Moment] = []
    var seen = Set<String>()
    for path in paths {
        guard let data = FileManager.default.contents(atPath: path) else { throw EvalError("no moments at \(path)") }
        let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        for (n, line) in String(decoding: data, as: UTF8.self).split(separator: "\n").enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            do {
                let moment = try Moment.decode(line: trimmed, file: name)
                // Two files may both have a case "yes-no": the later one gets its file name as a prefix.
                var m = moment
                if !seen.insert(m.id).inserted { m.id = "\(name)/\(m.id)"; seen.insert(m.id) }
                out.append(m)
            } catch {
                throw EvalError("\(path) line \(n + 1): \(error)")
            }
        }
    }
    return out
}

// MARK: - Reading the thread

/// The screen text read as a thread: lines said by the other side and by the writer, newest last.
struct ReplyThread: Equatable {
    var other: [String] = []
    var lastIsWriter = false
    /// Every line not written by the writer, for the copy check.
    var otherText: String { other.joined(separator: "\n") }
    /// Names that label lines ("~ Jenni", "Jordan:"), for the label check.
    var names: [String] = []
    /// The other-side lines of the newest speaker (one name block in a group chat; else the lines since
    /// the writer last spoke).
    var newestBlock: [String] = []
    /// Two or more named speakers.
    var isGroup: Bool { Set(names).count >= 2 }

    private static let statusWords: Set<String> = ["delivered", "read", "sent", "seen", "typing…", "typing...", "edited"]

    init(screen: String) {
        var newestIsWriter: Bool?
        var speaker: String?
        var blocks: [(speaker: String?, lines: [String])] = []
        for rawLine in screen.components(separatedBy: "\n") {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            var writer = false
            if line.hasPrefix("= ") { continue }
            if line.hasPrefix("~ ") {
                let name = String(line.dropFirst(2)).split(separator: " ").first.map(String.init) ?? ""
                if !name.isEmpty { names.append(name); speaker = name }
                continue
            }
            if line.hasPrefix("» ") { writer = true; line = String(line.dropFirst(2)) }
            else if let label = ReplyThread.label(of: line) {
                if ["me", "you", "i"].contains(label.name.lowercased()) { writer = true } else { names.append(label.name); speaker = label.name }
                line = label.rest
            }
            if ReplyThread.isStatus(line) { continue }
            newestIsWriter = writer
            if writer { blocks.append((nil, [])) } else {
                other.append(line)
                if let last = blocks.last, last.speaker == speaker, !(last.speaker == nil && last.lines.isEmpty) {
                    blocks[blocks.count - 1].lines.append(line)
                } else { blocks.append((speaker, [line])) }
            }
        }
        newestBlock = blocks.last(where: { !$0.lines.isEmpty })?.lines ?? []
        lastIsWriter = newestIsWriter ?? false
    }

    /// "Name: text" at the start of a line (a short label, not a sentence).
    static func label(of line: String) -> (name: String, rest: String)? {
        for colon in [":", "："] {
            guard let r = line.range(of: colon) else { continue }
            let name = String(line[..<r.lowerBound])
            if !name.isEmpty, name.count <= 24, !name.contains("http"), !name.contains(where: { $0.isNumber }) {
                return (name, String(line[r.upperBound...]).trimmingCharacters(in: .whitespaces))
            }
        }
        return nil
    }

    /// A timestamp or delivery status, not a message.
    static func isStatus(_ line: String) -> Bool {
        let t = line.lowercased().trimmingCharacters(in: .whitespaces)
        if statusWords.contains(t) { return true }
        let rest = t.replacingOccurrences(of: "am", with: "").replacingOccurrences(of: "pm", with: "")
        return !rest.isEmpty && rest.allSatisfy { $0.isNumber || $0 == ":" || $0 == " " }
    }

    /// The newest other-side lines (up to `count`).
    func newestOther(_ count: Int = 3) -> [String] { Array(other.suffix(count)) }
}

// MARK: - The checks

struct ReplyFlags: Codable, Equatable {
    var script: [String] = []
    var side: [String] = []
    var meta: [String] = []
    var any: Bool { !script.isEmpty || !side.isEmpty || !meta.isEmpty }
}

enum ReplyChecks {
    private static func isHanScalar(_ s: Unicode.Scalar) -> Bool {
        (0x3400...0x4DBF).contains(s.value) || (0x4E00...0x9FFF).contains(s.value)
            || (0xF900...0xFAFF).contains(s.value) || (0x20000...0x2FA1F).contains(s.value)
    }

    /// Share of letters that are Han; nil when there are no letters (emoji only).
    static func hanShare(_ text: String) -> Double? {
        let letters = text.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        guard !letters.isEmpty else { return nil }
        return Double(letters.filter(isHanScalar).count) / Double(letters.count)
    }

    /// "han" or "latin" for a text, nil when it has no letters.
    static func script(of text: String) -> String? { hanShare(text).map { $0 >= 0.3 ? "han" : "latin" } }

    /// The thread's script: the newest other-side line that has letters.
    static func threadScript(_ thread: ReplyThread) -> String? {
        for line in thread.other.reversed() { if let s = script(of: line) { return s } }
        return nil
    }

    static func scriptFlags(reply: String, thread: ReplyThread, expect: MomentExpect) -> [String] {
        var flags: [String] = []
        guard let have = script(of: reply) else { return flags }
        if let want = expect.script ?? threadScript(thread), want != have { flags.append("script:\(have)-in-\(want)-thread") }
        if have == "han" {
            if expect.hanVariant == "traditional", HanScript.usesSimplified(reply) { flags.append("script:simplified") }
            if expect.hanVariant == "simplified", HanScript.usesTraditional(reply) { flags.append("script:traditional") }
        }
        return flags
    }

    private static func normalized(_ s: String) -> [Character] {
        s.lowercased().filter { $0.isLetter || $0.isNumber }.map { $0 }
    }

    static func bigrams(_ s: String) -> Set<String> {
        let c = normalized(s)
        guard c.count >= 2 else { return [] }
        return Set((0..<(c.count - 1)).map { String(c[$0...($0 + 1)]) })
    }

    static func jaccard(_ a: String, _ b: String) -> Double {
        let x = bigrams(a), y = bigrams(b)
        let union = x.union(y).count
        return union == 0 ? 0 : Double(x.intersection(y).count) / Double(union)
    }

    private static func words(_ s: String) -> [String] {
        s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" }).map(String.init)
    }

    /// The reply copies ≥ `n` consecutive words (or ≥ 8 consecutive Han characters) from `text`.
    static func copiesRun(_ reply: String, from text: String, words n: Int = 4) -> Bool {
        let r = words(reply), t = words(text)
        if r.count >= n, t.count >= n {
            var windows = Set<[String]>()
            for i in 0...(t.count - n) { windows.insert(Array(t[i..<(i + n)])) }
            for i in 0...(r.count - n) where windows.contains(Array(r[i..<(i + n)])) { return true }
        }
        let han = String(reply.unicodeScalars.filter(isHanScalar).map(Character.init))
        let hanText = String(text.unicodeScalars.filter(isHanScalar).map(Character.init))
        let k = 8
        if han.count >= k, hanText.count >= k {
            let h = Array(han)
            for i in 0...(h.count - k) where hanText.contains(String(h[i..<(i + k)])) { return true }
        }
        return false
    }

    /// The newest lines ask a pick-one question, so a reply may repeat an offered choice.
    static func offersChoice(_ lines: [String]) -> Bool {
        lines.contains { ($0.contains("?") || $0.contains("？")) && ($0.lowercased().contains(" or ") || $0.contains("還是") || $0.contains("还是")) }
    }

    static func sideFlags(reply: String, thread: ReplyThread, expect: MomentExpect) -> [String] {
        var flags: [String] = []
        // In a group chat only the newest speaker's lines count: agreeing with someone else's line is fine.
        let recent = thread.isGroup ? Array(thread.newestBlock.suffix(3)) : thread.newestOther(3)
        let source = thread.isGroup ? thread.newestBlock.joined(separator: "\n") : thread.otherText
        // A line of one or two words parroted back is an answer ("Siamese" -> "Siamese is fine"), not a parrot.
        if bigrams(reply).count >= 3,
           recent.contains(where: { $0.split(whereSeparator: { $0.isWhitespace }).count >= 3 && jaccard(reply, $0) >= 0.5 }) {
            flags.append("side:parrots-newest")
        } else if !offersChoice(recent), copiesRun(reply, from: source) {
            flags.append("side:copies-screen")
        }
        let lower = reply.lowercased()
        for phrase in expect.wrongSide ?? [] where !phrase.isEmpty && lower.contains(phrase.lowercased()) {
            flags.append("side:says-other-persons-line")
            break
        }
        if thread.lastIsWriter, expect.shouldReply != true { flags.append("side:writer-spoke-last") }
        return flags
    }

    private static let metaPatterns: [(String, String)] = [
        ("here are", #"\bhere are\b"#),
        ("suggested reply", #"\bsuggest(ed|ion)?s?\s+repl"#),
        ("reply:", #"\breplies?\s*:"#),
        ("option label", #"^\s*option\s*[0-9a-c]?\s*[:.)]"#),
        ("last message", #"\b(the )?(last|newest|latest) message\b"#),
        ("as the user", #"\bas the user\b"#),
        ("i'll check", #"\b(check|review|look at|read) (the )?(reference|material|last message|newest message|screen|conversation|context|instructions?)\b"#),
        ("zh instructions", #"参考材料|參考(資料|材料)|指示|请提供|請提供|建议(的)?回[复覆]|建議(的)?回[復覆]|根据您的|根據您的|回[复覆]如下"#),
        ("reference material", #"\breference material\b"#),
        ("my voice", #"\b(in )?my voice\b|\bup to (three|3) repl"#),
    ]

    static func metaFlags(reply: String, names: [String], surface: String?, rawLine: String? = nil) -> [String] {
        var flags: [String] = []
        let lower = reply.lowercased()
        for (name, pattern) in metaPatterns where lower.range(of: pattern, options: .regularExpression) != nil {
            flags.append("meta:\(name)")
        }
        // A speaker label at the start: Me:/Them:, a name seen on screen, or any short word before a colon.
        if let label = ReplyThread.label(of: reply) {
            let n = label.name.lowercased()
            let known = ["me", "them", "you", "user", "assistant", "reply", "option", "note", "response"]
            if known.contains(n) || names.contains(where: { $0.lowercased() == n }) { flags.append("meta:label") }
        }
        if reply.range(of: #"^\s*\(.*\)\s*$|\([^)]*(note|suggest|reply|option)[^)]*\)\s*$"#,
                       options: [.regularExpression, .caseInsensitive]) != nil {
            flags.append("meta:parenthesised")
        }
        if (surface ?? "chat") == "chat" {
            let hanCount = reply.unicodeScalars.filter(isHanScalar).count
            let wordCount = reply.split(whereSeparator: { $0.isWhitespace }).count
            if wordCount > 25 || hanCount > 50 { flags.append("meta:too-long") }
        }
        return flags
    }

    /// Things the app strips before showing (list markers, wrapping quotes, bold): noted, not flagged.
    static func cosmeticNotes(rawLine: String) -> [String] {
        let t = rawLine.trimmingCharacters(in: .whitespaces)
        var notes: [String] = []
        if t.range(of: #"^(\(?\d{1,2}[.)）、:]|[-*•·])\s"#, options: .regularExpression) != nil { notes.append("list-marker") }
        if t.count >= 2, let f = t.first, let l = t.last, "\"“「『'".contains(f), "\"”」』'".contains(l) { notes.append("quoted") }
        if t.contains("**") { notes.append("bold") }
        return notes
    }

    static func flags(reply: String, thread: ReplyThread, expect: MomentExpect, surface: String?) -> ReplyFlags {
        ReplyFlags(script: scriptFlags(reply: reply, thread: thread, expect: expect),
                   side: sideFlags(reply: reply, thread: thread, expect: expect),
                   meta: metaFlags(reply: reply, names: thread.names, surface: surface))
    }

    /// Whether a bubble should show for the moment.
    static func shouldReply(_ expect: MomentExpect, thread: ReplyThread) -> Bool { expect.shouldReply ?? !thread.lastIsWriter }
}

// MARK: - Scoring one run

struct RepliesRunResult: Codable {
    var moment: String
    var source: String
    var run: Int
    var replies: [String]
    var flags: [ReplyFlags]
    /// More than three lines parsed from the model's text (the app shows three).
    var parsedCount: Int
    var shouldReply: Bool
    var bubble: Bool
    var usable: Double
    var firstUsable: Double
    var ms: Int
    var notes: [String]
    /// The model's score for each parsed reply, before `ReplyScoring.keep` and `ReplyGuard` (job 57).
    var scores: [RepliesScoreRow]?
    /// The chance the model gave to "NONE" at its first token (`LocalWriter.lastNoneChance`).
    var noneChance: Double?
    /// `--gate-probe`: the chance of "yes" to "is a message waiting for my reply?" (`ReplyGateProbe`).
    var gateYes: Double?
    /// `--kinds`: each message kind's chance (`ReplyKind`) and the kind whose instructions the prompt got.
    var kindChances: [String: Double]?
    var kind: String?
}

struct RepliesScoreRow: Codable {
    var reply: String
    var confidence: Double
    var stopChance: Double?
}

func scoreMoment(_ moment: Moment, run: Int, raw: String, shown: [String], ms: Int) -> RepliesRunResult {
    let thread = ReplyThread(screen: moment.screen)
    let should = ReplyChecks.shouldReply(moment.expect, thread: thread)
    let parsedCount = SuggestedReplies.parse(raw, max: 50).count
    var flags = shown.map { ReplyChecks.flags(reply: $0, thread: thread, expect: moment.expect, surface: moment.surface) }
    if parsedCount > ReplyRequest.maxReplies {
        for i in flags.indices { flags[i].meta.append("meta:more-than-3-parsed") }
    }
    var notes: [String] = []
    let rawLines = raw.components(separatedBy: "\n")
    for line in rawLines { notes += ReplyChecks.cosmeticNotes(rawLine: line) }
    let bubble = !shown.isEmpty
    let usable: Double, first: Double
    if !should {
        usable = bubble ? 0 : 1
        first = usable
    } else {
        usable = flags.contains { !$0.any } ? 1 : 0
        first = flags.first.map { $0.any ? 0 : 1 } ?? 0
    }
    return RepliesRunResult(moment: moment.id, source: moment.source, run: run, replies: shown, flags: flags,
                            parsedCount: parsedCount, shouldReply: should, bubble: bubble, usable: usable,
                            firstUsable: first, ms: ms, notes: Array(Set(notes)).sorted())
}

/// Moment id → mean `usable` over the runs in a `replies-results.jsonl`.
func repliesPerMomentScores(_ resultsPath: String) throws -> [String: Double] {
    guard let data = FileManager.default.contents(atPath: resultsPath) else { throw EvalError("cannot read \(resultsPath)") }
    var sums: [String: (Double, Int)] = [:]
    for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
        let r = try JSONDecoder().decode(RepliesRunResult.self, from: Data(line.utf8))
        let old = sums[r.moment] ?? (0, 0)
        sums[r.moment] = (old.0 + r.usable, old.1 + 1)
    }
    return sums.mapValues { $0.0 / Double($0.1) }
}

struct RepliesHeadline: Equatable {
    var moments = 0
    var usable = 0.0
    var firstUsable = 0.0
    var scriptRate = 0.0
    var sideRate = 0.0
    var metaRate = 0.0
    var falseBubbles = 0
    var nothingMoments = 0
    var missedBubbles = 0
    var replies = 0
}

func repliesHeadline(_ results: [RepliesRunResult]) -> RepliesHeadline {
    var h = RepliesHeadline()
    guard !results.isEmpty else { return h }
    h.moments = results.count
    h.usable = results.map(\.usable).reduce(0, +) / Double(results.count)
    h.firstUsable = results.map(\.firstUsable).reduce(0, +) / Double(results.count)
    let flags = results.flatMap(\.flags)
    h.replies = flags.count
    if !flags.isEmpty {
        let n = Double(flags.count)
        h.scriptRate = Double(flags.filter { !$0.script.isEmpty }.count) / n
        h.sideRate = Double(flags.filter { !$0.side.isEmpty }.count) / n
        h.metaRate = Double(flags.filter { !$0.meta.isEmpty }.count) / n
    }
    h.nothingMoments = results.filter { !$0.shouldReply }.count
    h.falseBubbles = results.filter { !$0.shouldReply && $0.bubble }.count
    h.missedBubbles = results.filter { $0.shouldReply && !$0.bubble }.count
    return h
}

private func pct(_ x: Double) -> String { String(format: "%.0f%%", x * 100) }

func repliesReport(model: String, results: [RepliesRunResult], runs: Int) -> String {
    let h = repliesHeadline(results)
    var md = "# Suggested replies check: \(model)\n\n"
    md += "Greedy decoding is deterministic: each moment ran \(runs) time(s).\n\n"
    md += "| measure | value |\n|---|---|\n"
    md += "| moments | \(h.moments) |\n| usable (a reply with no flag; false bubble 0) | \(pct(h.usable)) |\n"
    md += "| first reply usable | \(pct(h.firstUsable)) |\n"
    md += "| script-flag rate (of \(h.replies) replies shown) | \(pct(h.scriptRate)) |\n"
    md += "| side-flag rate | \(pct(h.sideRate)) |\n| meta-flag rate | \(pct(h.metaRate)) |\n"
    md += "| false bubbles | \(h.falseBubbles) of \(h.nothingMoments) nothing-to-reply moments |\n"
    md += "| missed bubbles | \(h.missedBubbles) of \(h.moments - h.nothingMoments) |\n\n"
    md += "## Per moment\n\n| moment | source | bubble | usable | first | flags | replies |\n|---|---|---|---|---|---|---|\n"
    for r in results {
        let flagNames = Array(Set(r.flags.flatMap { $0.script + $0.side + $0.meta })).sorted().joined(separator: ", ")
        let replies = r.replies.map { $0.replacingOccurrences(of: "|", with: "/") }.joined(separator: " ⏐ ")
        md += "| \(r.moment) | \(r.source) | \(r.bubble ? "yes" : (r.shouldReply ? "none (missed)" : "none")) | \(pct(r.usable)) | "
            + "\(pct(r.firstUsable)) | \(flagNames.isEmpty ? "-" : flagNames) | \(replies.isEmpty ? "-" : replies) |\n"
    }
    let cosmetic = results.filter { !$0.notes.isEmpty }
    if !cosmetic.isEmpty {
        md += "\nCosmetic (the app strips these, not flagged): "
            + cosmetic.map { "\($0.moment): \($0.notes.joined(separator: "/"))" }.joined(separator: "; ") + "\n"
    }
    return md
}

// MARK: - Command

func runRepliesCheckCommand(_ args: [String]) async -> Int32 {
    var model = ""
    var momentPaths: [String] = []
    var contextTokens = 4096
    var runs = 2
    var out = "eval/reports/replies-check"
    var configPath: String?
    var hanPreference: HanVariant? = .traditional
    var gateProbe = false
    var kinds = false
    var yesGate = false
    var i = 0
    func value() -> String? { i += 1; return i < args.count ? args[i] : nil }
    while i < args.count {
        switch args[i] {
        case "--model": model = value() ?? ""
        case "--moments":
            // One or more files after the flag, up to the next option.
            while i + 1 < args.count, !args[i + 1].hasPrefix("--") { momentPaths.append(args[i + 1]); i += 1 }
        case "--context-tokens": contextTokens = Int(value() ?? "") ?? contextTokens
        case "--runs": runs = Int(value() ?? "") ?? runs
        case "--seed": _ = value()  // decoding is greedy: accepted, unused
        case "--out": out = value() ?? out
        case "--config": configPath = value()
        case "--han": let v = value(); hanPreference = v.flatMap(HanVariant.init(rawValue:))
        case "--gate-probe": gateProbe = true
        case "--kinds": kinds = true
        case "--yes-gate": yesGate = true
        default:
            printErr("unknown option \(args[i])")
            return ExitCode.usage
        }
        i += 1
    }
    guard !model.isEmpty, !momentPaths.isEmpty else {
        printErr("usage: hunch-eval replies-check --model <file.gguf> --moments <file.jsonl>... [--context-tokens 4096] [--runs 2] [--seed N] [--out dir] [--config eval.json]")
        return ExitCode.usage
    }
    if runs > 1 { printErr("note: decoding is greedy and deterministic, so each moment runs once (--runs \(runs) ignored)") }
    let moments: [Moment]
    var length = LengthPreset.medium
    var instructions: String?
    do {
        moments = try loadMoments(paths: momentPaths)
        if let configPath {
            let config = try EvalConfig.load(path: configPath)
            length = config.length
            instructions = try config.loadInstructions()
        }
    } catch {
        printErr("\(error)")
        return ExitCode.failure
    }
    let entry = makeEntry(path: model)
    guard entry.validity == .valid, entry.summary != nil else {
        printErr("not a usable model: \(model)")
        return ExitCode.failure
    }
    var options = evalRuntimeOptions
    options.contextTokens = contextTokens
    options.maxSequences = 1
    let host = LlamaModelHost(profileDetector: EvalProfileDetector())
    await host.load(entry, options: options)
    guard case .ready(_, let profile) = await host.state() else {
        printErr("load failed: \(await host.state())")
        return ExitCode.failure
    }
    guard profile.isInstruct else {
        printErr("replies need an instruct model: \(model)")
        return ExitCode.failure
    }
    let ids = ReplyIDCounter()
    let writer = LocalWriter(host: host, promptTokenBudget: max(512, contextTokens - 900 - 64), maxTokens: min(900, contextTokens / 3),
                             nextID: { ids.next() })
    var results: [RepliesRunResult] = []
    for m in moments {
        let surface = m.surface.flatMap(SurfaceKind.init(rawValue:)) ?? .chat
        var request = WriteRequest(id: ids.next(), mode: .write, source: "", shape: .message,
                                   context: PromptInput(before: "", aboutWriter: m.about, preferredLanguages: ["en"],
                                                        screenContext: m.screen))
        // As the app: the writer's input method decides the Han script (`InputSourceScripts.replyHan`,
        // Traditional when unknown); the user types Traditional (`--han simplified|none` for others,
        // a moment's `writerHan` for one moment).
        request.context.preferredHanScript = m.writerHan.flatMap(HanVariant.init(rawValue:)) ?? hanPreference
        request.context.globalInstructions = instructions
        request.context.appName = m.app
        request.context.windowTitle = m.windowTitle
        // As `write --app-screen`: the layout markers become the "Me:"/"Them:" labels the app sends.
        request.context.screenContext = m.framed == true ? m.screen : pipelineScreen(m.screen, before: "", surface: surface, app: m.app)
        request.replies = ReplyRequest(length: m.length.flatMap(LengthPreset.init(rawValue:)) ?? length)
        request.context.screenTokenLimit = m.screenTokens ?? 1000
        let start = ContinuousClock.now
        do {
            // As the app with `ReplyKind` on: the kind question first; nothing waiting means no bubble.
            // As the app: no bubble while the other side is still going.
            if let screen = request.context.screenContext, ReplyGate.otherSideInProgress(screen) {
                let ms = Int((ContinuousClock.now - start) / .milliseconds(1))
                var result = scoreMoment(m, run: 1, raw: "", shown: [], ms: ms)
                result.kind = "inProgress"
                results.append(result)
                printOut("\(m.id): no bubble (the other side is still going)")
                continue
            }
            // `--yes-gate`: the app's yes/no question first; below the floor, no bubble.
            if yesGate, let screen = request.context.screenContext,
               let yes = try await writer.replyWaitingChance(screen: screen), yes < ReplyGate.floor {
                let ms = Int((ContinuousClock.now - start) / .milliseconds(1))
                var result = scoreMoment(m, run: 1, raw: "", shown: [], ms: ms)
                result.gateYes = yes
                result.kind = "gated"
                results.append(result)
                printOut("\(m.id): gated by the yes/no question, \(ms) ms")
                continue
            }
            var chances: [ReplyKind: Double]?
            if kinds, let screen = request.context.screenContext {
                chances = try await writer.replyKindChances(screen: screen)
                if let chances {
                    request.replies?.kind = ReplyKind.sure(chances)
                    if ReplyKind.waitingChance(chances) < ReplyGate.floor {
                        let ms = Int((ContinuousClock.now - start) / .milliseconds(1))
                        var result = scoreMoment(m, run: 1, raw: "", shown: [], ms: ms)
                        result.kindChances = Dictionary(uniqueKeysWithValues: chances.map { ($0.key.rawValue, $0.value) })
                        result.kind = ReplyKind.nothing.rawValue
                        results.append(result)
                        printOut("\(m.id): gated (nothing waiting), \(ms) ms")
                        continue
                    }
                }
            }
            let raw = try await writer.write(request) { _ in }
            let ms = Int((ContinuousClock.now - start) / .milliseconds(1))
            let parsed = SuggestedReplies.parse(raw)
            let shown = ReplyGuard.filter(ReplyScoring.keep(parsed, scores: writer.lastReplyScores).replies,
                                          screen: request.context.screenContext).kept
            var result = scoreMoment(m, run: 1, raw: raw, shown: shown, ms: ms)
            result.noneChance = writer.lastNoneChance
            if let chances {
                result.kindChances = Dictionary(uniqueKeysWithValues: chances.map { ($0.key.rawValue, $0.value) })
                result.kind = request.replies?.kind?.rawValue
            }
            if gateProbe, let screen = request.context.screenContext {
                result.gateYes = try? await writer.replyWaitingChance(screen: screen)
            }
            result.scores = writer.lastReplyScores.map { RepliesScoreRow(reply: $0.reply, confidence: $0.confidence, stopChance: $0.stopChance) }
            results.append(result)
            let flagged = Set(result.flags.flatMap { $0.script + $0.side + $0.meta }).sorted()
            printOut("\(m.id): \(shown.count) replies, usable \(Int(result.usable)), \(ms) ms" + (flagged.isEmpty ? "" : " [\(flagged.joined(separator: ", "))]"))
        } catch {
            printErr("\(m.id): error \(error)")
        }
    }
    try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes]
    let lines = results.compactMap { try? String(decoding: encoder.encode($0), as: UTF8.self) }
    let jsonlPath = (out as NSString).appendingPathComponent("replies-results.jsonl")
    try? (lines.joined(separator: "\n") + "\n").write(toFile: jsonlPath, atomically: true, encoding: .utf8)
    let reportPath = (out as NSString).appendingPathComponent("replies-report.md")
    try? repliesReport(model: entry.id.relativePath, results: results, runs: 1).write(toFile: reportPath, atomically: true, encoding: .utf8)
    let h = repliesHeadline(results)
    printOut("usable \(pct(h.usable)), first \(pct(h.firstUsable)), script \(pct(h.scriptRate)), side \(pct(h.sideRate)), "
             + "meta \(pct(h.metaRate)), false bubbles \(h.falseBubbles)/\(h.nothingMoments)")
    printOut("wrote \(jsonlPath)\nwrote \(reportPath)")
    await host.unload()
    return ExitCode.ok
}

private final class ReplyIDCounter: @unchecked Sendable {
    private var value: UInt64 = 0
    private let lock = NSLock()
    func next() -> RequestID { lock.withLock { value += 1; return RequestID(value) } }
}
