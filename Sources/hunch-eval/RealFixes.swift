// `real-fixes`: scores autocorrect on the user's own typing, with no labeling. The opt-in typing
// samples keep what was typed (Hunch's fixes undone), what the field held at the end and each fix, so
// what the user let stand and what they put back is already known:
// - a fix still there at the end is a real slip and its answer (kept);
// - a fix the user undid is a word to leave alone (put back).
// `real-fixes --out dir` writes that as autocorrect cases (`cases.jsonl`, for `autocorrect --samples` and
// `rewrite --sets`) and what became of the live fixes; `real-fixes --score dir --results name=file…`
// scores any run's output on them. Personal: writes under eval/local/ only.
import Foundation
import HunchCore
import HunchHistory
import HunchText

// MARK: Word differences

/// Where two word lists differ: `a`'s words `from` became `b`'s words `to` (either may be empty).
struct WordHunk: Equatable, Sendable {
    var from: Range<Int>
    var to: Range<Int>
}

enum WordDiff {
    /// Lowercased, punctuation off the ends, curly apostrophes straight. Spelling only.
    static func norm(_ word: String) -> String {
        word.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            .trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
    }

    static func words(_ text: String) -> [String] { text.split(whereSeparator: \.isWhitespace).map(String.init) }

    /// The places where `a` and `b` differ, by a longest common subsequence.
    static func hunks(_ a: [String], _ b: [String]) -> [WordHunk] {
        let n = a.count, m = b.count
        var l = [[Int32]](repeating: [Int32](repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                l[i][j] = a[i] == b[j] ? l[i + 1][j + 1] + 1 : max(l[i + 1][j], l[i][j + 1])
            }
        }
        var out: [WordHunk] = []
        var i = 0, j = 0
        while i < n || j < m {
            if i < n, j < m, a[i] == b[j] { i += 1; j += 1; continue }
            let (i0, j0) = (i, j)
            while i < n || j < m {
                if i < n, j < m, a[i] == b[j] { break }
                if j >= m || (i < n && l[i + 1][j] >= l[i][j + 1]) { i += 1 } else { j += 1 }
            }
            out.append(WordHunk(from: i0..<i, to: j0..<j))
        }
        // A run of as many words on both sides is that many single changes.
        return out.flatMap { h in
            h.from.count == h.to.count && h.from.count > 1
                ? (0..<h.from.count).map { k in
                    WordHunk(from: (h.from.lowerBound + k)..<(h.from.lowerBound + k + 1),
                             to: (h.to.lowerBound + k)..<(h.to.lowerBound + k + 1))
                } : [h]
        }
    }

    /// What `a`'s words `range` became in `b`, given their hunks: unchanged words plus any overlapping hunk.
    static func mapped(_ range: Range<Int>, _ hunks: [WordHunk], a: [String], b: [String]) -> [String] {
        var out: [String] = []
        var i = range.lowerBound
        while i < range.upperBound {
            if let h = hunks.first(where: { $0.from.contains(i) }) {
                out += b[h.to]
                i = h.from.upperBound
            } else {
                out.append(a[i])
                i += 1
            }
        }
        return out
    }
}

// MARK: Cases

/// What the user let stand and put back in one typing sample.
struct RealFixCase: Codable, Sendable {
    struct Place: Codable, Sendable {
        /// Words of `typed`.
        var from: Int
        var to: Int
        var typed: String
        var fixed: String
    }
    var id: String
    var app: String?
    var typed: String
    var final: String
    /// Fixes still there at the end: slips, with their answer.
    var kept: [Place]
    /// Words Hunch changed and the user put back.
    var putBack: [Place]
}

private struct RawSample: Decodable {
    struct Fix: Decodable { var from: String; var to: String }
    var capturedAt: String
    var app: String?
    var surface: SurfaceKind?
    var typed: String
    var final: String
    var fixes: [Fix]
    var verified: Bool
    var keys: [RecordedKey]?
}

/// Counts of the live fixes, by what became of them.
struct LiveFixCounts: Sendable {
    var kept = 0, putBack = 0, changed = 0, styleOnly = 0
}

enum RealFixes {
    /// The words a fix changed, with the words around them that it left alone taken off.
    static func core(_ from: String, _ to: String) -> (from: [String], to: [String]) {
        var a = WordDiff.words(from).map(WordDiff.norm), b = WordDiff.words(to).map(WordDiff.norm)
        while let x = a.first, let y = b.first, x == y { a.removeFirst(); b.removeFirst() }
        while let x = a.last, let y = b.last, x == y { a.removeLast(); b.removeLast() }
        return (a, b)
    }

    static func find(_ run: [String], in words: [String], from start: Int = 0) -> Int? {
        guard !run.isEmpty, words.count >= run.count, start <= words.count - run.count else { return nil }
        return (start...(words.count - run.count)).first { Array(words[$0..<($0 + run.count)]) == run }
    }

    /// Sorts one sample's fixes. `typed` has Hunch's fixes undone, so every spelling difference to `final`
    /// is a fix that stayed. A fix whose typed words are still in the final text, and its answer isn't,
    /// was put back (by an undo, or typed again).
    static func sort(typed: String, final: String, fixes: [(from: String, to: String)],
                     counts: inout LiveFixCounts) -> (kept: [RealFixCase.Place], putBack: [RealFixCase.Place]) {
        let typedWords = WordDiff.words(typed), finalWords = WordDiff.words(final)
        let a = typedWords.map(WordDiff.norm), b = finalWords.map(WordDiff.norm)
        let hunks = WordDiff.hunks(a, b)
        let kept = hunks.filter { !$0.from.isEmpty && !$0.to.isEmpty }.map { h in
            RealFixCase.Place(from: h.from.lowerBound, to: h.from.upperBound,
                              typed: typedWords[h.from].joined(separator: " "),
                              fixed: finalWords[h.to].joined(separator: " "))
        }
        var putBack: [RealFixCase.Place] = []
        var undone = Set<Int>()
        for (i, f) in fixes.enumerated() where !undone.contains(i) {
            let c = core(f.from, f.to)
            guard !c.from.isEmpty || !c.to.isEmpty else { counts.styleOnly += 1; continue }
            // A later edit straight back is Hunch's own undo.
            let undo = fixes.indices.first { $0 > i && !undone.contains($0) && core(fixes[$0].from, fixes[$0].to) == (c.to, c.from) }
            if let undo { undone.insert(undo) }
            let hasTo = find(c.to, in: b) != nil
            let at = find(c.from, in: a)
            if let at, find(c.from, in: b) != nil, undo != nil || !hasTo {
                let range = at..<(at + c.from.count)
                counts.putBack += 1
                if !kept.contains(where: { $0.from < range.upperBound && range.lowerBound < $0.to }),
                   !putBack.contains(where: { $0.from == at }) {
                    putBack.append(.init(from: range.lowerBound, to: range.upperBound,
                                         typed: typedWords[range].joined(separator: " "), fixed: c.to.joined(separator: " ")))
                }
            } else if hasTo {
                counts.kept += 1
            } else {
                counts.changed += 1
            }
        }
        return (kept, putBack)
    }

    /// The slip kind, for the autocorrect report's breakdown only.
    static func kind(_ typed: String, _ fixed: String) -> TypoSlip.Kind {
        let t = WordDiff.words(typed), f = WordDiff.words(fixed)
        if t.count < f.count { return .joinWords }
        if t.count > f.count { return .spaceInside }
        let a = WordDiff.norm(typed), b = WordDiff.norm(fixed)
        if a.contains(where: \.isNumber) { return .numberRow }
        if b.replacingOccurrences(of: "'", with: "") == a { return .apostropheDropped }
        if a.count == b.count { return a.sorted() == b.sorted() ? .swap : .wrongKey }
        if a.count < b.count { return .omit }
        return zip(a, a.dropFirst()).contains(where: ==) ? .double : .extraKey
    }
}

// MARK: Score

struct RealFixScore: Sendable {
    var cases = 0, words = 0
    var kept = 0, keptSame = 0, keptOther = 0
    var putBack = 0, putBackAgain = 0
    /// Changes where the live app made none that stayed: of a word the spell checker flags, and of a real word.
    var newOnFlagged = 0, newOnReal = 0
    /// Lowercase words the spell checker flags in the output.
    var flaggedLeft = 0
}

private func scoreRealFixes(_ cases: [RealFixCase], outputs: [String: String], flagged: (String) -> Bool,
                            notes: inout [String]) -> (total: RealFixScore, perCase: [String: RealFixScore]) {
    var total = RealFixScore()
    var perCase: [String: RealFixScore] = [:]
    for c in cases {
        guard let output = outputs[c.id] else { continue }
        var s = RealFixScore(cases: 1)
        let typedWords = WordDiff.words(c.typed), outWords = WordDiff.words(output)
        let a = typedWords.map(WordDiff.norm), b = outWords.map(WordDiff.norm)
        let hunks = WordDiff.hunks(a, b)
        s.words = a.count
        func became(_ p: RealFixCase.Place) -> String {
            WordDiff.mapped(p.from..<p.to, hunks, a: a, b: b).joined(separator: " ")
        }
        func normal(_ text: String) -> String { WordDiff.words(text).map(WordDiff.norm).joined(separator: " ") }
        for p in c.kept {
            s.kept += 1
            let now = became(p)
            if now == normal(p.fixed) { s.keptSame += 1 } else if now != normal(p.typed) {
                s.keptOther += 1
                notes.append("other\t\(c.id)\t\(p.typed)\t\(now)\t(kept: \(p.fixed))")
            } else { notes.append("missed\t\(c.id)\t\(p.typed)\t\t(kept: \(p.fixed))") }
        }
        for p in c.putBack {
            s.putBack += 1
            if became(p) != normal(p.typed) {
                s.putBackAgain += 1
                notes.append("again\t\(c.id)\t\(p.typed)\t\(became(p))")
            }
        }
        for h in hunks where !(c.kept + c.putBack).contains(where: { $0.from < h.from.upperBound && h.from.lowerBound < $0.to }) {
            let from = typedWords[h.from].joined(separator: " "), to = outWords[h.to].joined(separator: " ")
            if a[h.from].contains(where: flagged) {
                s.newOnFlagged += 1
                notes.append("new\t\(c.id)\t\(from)\t\(to)")
            } else {
                s.newOnReal += 1
                notes.append("new on a real word\t\(c.id)\t\(from)\t\(to)")
            }
        }
        s.flaggedLeft = outWords.filter { !$0.contains(where: \.isUppercase) && flagged(WordDiff.norm($0)) }.count
        perCase[c.id] = s
        total.add(s)
    }
    return (total, perCase)
}

extension RealFixScore {
    mutating func add(_ s: RealFixScore) {
        cases += s.cases; words += s.words
        kept += s.kept; keptSame += s.keptSame; keptOther += s.keptOther
        putBack += s.putBack; putBackAgain += s.putBackAgain
        newOnFlagged += s.newOnFlagged; newOnReal += s.newOnReal; flaggedLeft += s.flaggedLeft
    }
}

/// Mean difference per case-resample (paired bootstrap over cases), 95 % interval.
func pairedBootstrap(_ diffs: [Double], rounds: Int = 2000, seed: UInt64 = 7) -> (low: Double, high: Double) {
    guard !diffs.isEmpty else { return (0, 0) }
    var rng = SeededGenerator(seed: seed)
    var sums: [Double] = []
    for _ in 0..<rounds {
        var t = 0.0
        for _ in diffs.indices { t += diffs[Int.random(in: diffs.indices, using: &rng)] }
        sums.append(t)
    }
    sums.sort()
    return (sums[Int(0.025 * Double(rounds))], sums[Int(0.975 * Double(rounds)) - 1])
}

// MARK: Command

func runRealFixesCommand(_ args: [String]) -> Int32 {
    let parsed = ParsedArgs(args, valueOptions: ["--samples", "--since", "--until", "--out", "--score", "--results"])
    do {
        if let dir = parsed.value("--score") { return try scoreCommand(dir, results: parsed.values("--results")) }
        return try exportCommand(parsed)
    } catch {
        printErr("real-fixes: \(error)")
        return ExitCode.failure
    }
}

private func exportCommand(_ parsed: ParsedArgs) throws -> Int32 {
    let samples = parsed.value("--samples") ?? NSHomeDirectory() + "/Library/Logs/Hunch/typing-samples.jsonl"
    let out = parsed.value("--out") ?? "eval/local/real-fixes"
    guard out.hasPrefix("eval/local/") else {
        printErr("real-fixes writes personal text: --out must be under eval/local/ (git-ignored)")
        return ExitCode.usage
    }
    var counts = LiveFixCounts()
    var real: [RealFixCase] = []
    var replay: [AutocorrectSample] = []
    var words = 0, skipped = 0
    for (n, line) in try String(contentsOfFile: samples, encoding: .utf8).split(separator: "\n").enumerated() {
        guard let s = try? JSONDecoder().decode(RawSample.self, from: Data(line.utf8)) else { skipped += 1; continue }
        if let since = parsed.value("--since"), s.capturedAt < since { continue }
        if let until = parsed.value("--until"), s.capturedAt >= until { continue }
        // Hunch's autocorrect is English only here; very long texts are mostly pasted.
        guard !s.typed.contains(where: isCJK), WordDiff.words(s.typed).count <= 400 else { skipped += 1; continue }
        let id = "rf-\(n + 1)"
        let sorted = RealFixes.sort(typed: s.typed, final: s.final, fixes: s.fixes.map { ($0.from, $0.to) }, counts: &counts)
        words += WordDiff.words(s.typed).count
        real.append(RealFixCase(id: id, app: s.app, typed: s.typed, final: s.final, kept: sorted.kept, putBack: sorted.putBack))
        // The final text is the reference the autocorrect eval scores against; slips by its word numbers.
        let a = WordDiff.words(s.typed).map(WordDiff.norm), b = WordDiff.words(s.final).map(WordDiff.norm)
        let slips = WordDiff.hunks(a, b).filter { !$0.from.isEmpty && !$0.to.isEmpty }.map { h in
            AutocorrectSample.Slip(kind: RealFixes.kind(a[h.from].joined(separator: " "), b[h.to].joined(separator: " ")),
                                   words: [h.to.lowerBound, h.to.upperBound])
        }
        replay.append(AutocorrectSample(id: id, surface: s.surface == .unknown ? .chat : s.surface, app: s.app, clean: s.final,
                                        typed: s.typed, slips: slips, keys: s.keys, screen: nil))
    }
    try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
    func write<T: Encodable>(_ items: [T], _ name: String) throws {
        let text = try items.map { String(decoding: try encoder.encode($0), as: UTF8.self) }.joined(separator: "\n") + "\n"
        try text.write(toFile: out + "/" + name, atomically: true, encoding: .utf8)
    }
    try write(real, "fixes.jsonl")
    try write(replay, "cases.jsonl")
    let spelling = counts.kept + counts.putBack + counts.changed
    printOut("""
        \(real.count) messages, \(words) words (\(skipped) skipped)
        live spelling fixes \(spelling): kept \(counts.kept) (\(fmtPct(counts.kept, spelling))), put back \(counts.putBack) \
        (\(fmtPct(counts.putBack, spelling))), changed to something else \(counts.changed) (\(fmtPct(counts.changed, spelling))); \
        capitals or punctuation only \(counts.styleOnly)
        for replay: \(real.reduce(0) { $0 + $1.kept.count }) slips with a kept answer, \
        \(real.reduce(0) { $0 + $1.putBack.count }) words to leave alone, \(replay.filter { $0.keys != nil }.count) messages with key timing
        wrote \(out)/cases.jsonl, fixes.jsonl
        """)
    return ExitCode.ok
}

/// Outputs by case id: an autocorrect-results.csv (reads 1), or a JSON Lines file with id, output and
/// maybe `mode` (`name=file:mode`).
private func loadOutputs(_ spec: String) throws -> [String: String] {
    var out: [String: String] = [:]
    if spec.hasSuffix(".csv") {
        var header: [String] = []
        for line in try String(contentsOfFile: spec, encoding: .utf8).split(separator: "\n") {
            let f = csvFields(String(line))
            if header.isEmpty { header = f; continue }
            guard let id = header.firstIndex(of: "id"), let o = header.firstIndex(of: "output"),
                  let r = header.firstIndex(of: "reads"), f.count > max(id, o, r), Double(f[r]) == 1 else { continue }
            out[f[id]] = f[o].replacingOccurrences(of: "\\n", with: "\n")
        }
        return out
    }
    let parts = spec.components(separatedBy: ".jsonl:")
    let path = parts.count == 2 ? parts[0] + ".jsonl" : spec
    for line in try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n") {
        guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let id = o["id"] as? String, let text = o["output"] as? String else { continue }
        if parts.count == 2, o["mode"] as? String != parts[1] { continue }
        out[id] = text
    }
    return out
}

func csvFields(_ line: String) -> [String] {
    var out: [String] = [], field = "", quoted = false
    var i = line.startIndex
    while i < line.endIndex {
        let c = line[i]
        let next = line.index(after: i)
        if quoted, c == "\"", next < line.endIndex, line[next] == "\"" {
            field.append("\"")
            i = line.index(after: next)
            continue
        }
        if c == "\"" { quoted.toggle() } else if c == ",", !quoted { out.append(field); field = "" } else { field.append(c) }
        i = next
    }
    out.append(field)
    return out
}

private func scoreCommand(_ dir: String, results: [String]) throws -> Int32 {
    guard !results.isEmpty else {
        printErr("usage: hunch-eval real-fixes --score <dir> --results name=autocorrect-results.csv [name=rewrite-results.jsonl:mode]…")
        return ExitCode.usage
    }
    var cases: [RealFixCase] = []
    for line in try String(contentsOfFile: dir + "/fixes.jsonl", encoding: .utf8).split(separator: "\n") {
        cases.append(try JSONDecoder().decode(RealFixCase.self, from: Data(line.utf8)))
    }
    let learned = loadLearnedPlaces().words
    let spell = SystemSpellChecker.cached()
    func flagged(_ word: String) -> Bool {
        word.count >= 2 && word.allSatisfy { $0.isLetter || $0 == "'" } && !learned.contains(word)
            && !CommonEnglish.contains(word) && spell.isMisspelled(word, languages: ["en"])
    }
    var md = "| run | messages | kept fixes made again | fixed differently | put-back fixes made again | new fixes of misspelled words | new changes of real words | misspelled words left per 100 |\n|---|---|---|---|---|---|---|---|\n"
    var first: [String: RealFixScore]?
    var compare = ""
    for spec in results {
        let parts = spec.split(separator: "=", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { throw EvalError("--results takes name=file, got \(spec)") }
        let outputs = parts[1] == "typed" ? Dictionary(uniqueKeysWithValues: cases.map { ($0.id, $0.typed) })
            : parts[1] == "live" ? Dictionary(uniqueKeysWithValues: cases.map { ($0.id, $0.final) })
            : try loadOutputs(parts[1])
        var notes: [String] = []
        let (s, per) = scoreRealFixes(cases, outputs: outputs, flagged: flagged, notes: &notes)
        md += "| \(parts[0]) | \(s.cases) | \(s.keptSame)/\(s.kept) (\(fmtPct(s.keptSame, s.kept))) | \(s.keptOther) "
            + "| \(s.putBackAgain)/\(s.putBack) (\(fmtPct(s.putBackAgain, s.putBack))) | \(s.newOnFlagged) | \(s.newOnReal) "
            + "| \(String(format: "%.2f", 100 * Double(s.flaggedLeft) / Double(max(1, s.words)))) |\n"
        try (notes.joined(separator: "\n") + "\n").write(toFile: dir + "/notes-\(parts[0]).tsv", atomically: true, encoding: .utf8)
        if let first {
            func diff(_ name: String, _ f: (RealFixScore) -> Int) -> String {
                let d = cases.compactMap { c in per[c.id].flatMap { p in first[c.id].map { Double(f(p) - f($0)) } } }
                let ci = pairedBootstrap(d)
                return "\(name) \(String(format: "%+.0f [%+.0f, %+.0f]", d.reduce(0, +), ci.low, ci.high))"
            }
            compare += "- \(parts[0]) against the first run (total over messages, 95 % interval): "
                + [diff("kept fixes", \.keptSame), diff("put-back again", \.putBackAgain), diff("real words changed", \.newOnReal),
                   diff("misspelled left", \.flaggedLeft)].joined(separator: "; ") + "\n"
        } else { first = per }
    }
    md += "\n" + compare
    printOut(md)
    try md.write(toFile: dir + "/score.md", atomically: true, encoding: .utf8)
    return ExitCode.ok
}

// MARK: Learned words check

/// `learned-junk [--out eval/local/…tsv]`: the active learned words the spell checker flags, with what
/// it would make of them and how they were earned. A typo learned as a word is never fixed again and can
/// be offered as a fix. Personal: the list goes to a file under eval/local/, only counts are printed.
func runLearnedJunkCommand(_ args: [String]) -> Int32 {
    let parsed = ParsedArgs(args, valueOptions: ["--out"])
    let out = parsed.value("--out") ?? "eval/local/learned-junk.tsv"
    guard out.hasPrefix("eval/local/") else { printErr("learned-junk: --out must be under eval/local/"); return ExitCode.usage }
    let (model, state) = EncryptedHistoryStore().loadResult()
    var lines = ["word\torigin\tpositive\tnegative\tdays\tfields\tskips\trejections\tchecked\tmisspelled\tcorrection\tcandidates\tapps"]
    var active = 0, misspelled = 0
    let languages = Locale.preferredLanguages
    let suggester = SystemCorrectionSuggester()
    for (_, e) in model.entries.sorted(by: { $0.key < $1.key }) where e.active && !e.blocked {
        active += 1
        let word = e.text.trimmingCharacters(in: .whitespaces)
        let bad = SystemSpellChecker().lookupMisspelled(word, languages: languages) ?? false
        if bad { misspelled += 1 }
        let fix = bad ? suggester.correction(for: word, context: word, languages: languages) : nil
        lines.append([word, "\(e.origin)", "\(e.positive)", "\(e.negative)", "\(e.days.count)", "\(e.fields.count)", "\(e.skips)",
                      "\(e.rejections)", "\(e.typoChecked)", "\(bad)", fix ?? "-", "", "\(e.apps.count)"].joined(separator: "\t"))
    }
    do { try (lines.joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8) } catch {
        printErr("learned-junk: \(error)")
        return ExitCode.failure
    }
    printOut("\(active) active learned words (history \(state)), \(misspelled) flagged by the spell checker; list in \(out)")
    return ExitCode.ok
}
