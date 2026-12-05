// Length-gate simulation (2026-12-04): replays stop rules for dynamic length offline on a judged suite run
// whose candidate arm wrote the open path (`--dynamic mean:-99:15 --dynamic-start 7 --trim off --floor -99`).
// Every stricter rule only stops the same greedy path earlier, so its suggestion is a prefix of the open one,
// and under the judges' word-by-word rule a prefix of n words keeps min(taken, n) of the open text's words.
//
//   hunch-eval length-sim --run <suite run folder> [--out report.md]
import Foundation
import HunchCore
import HunchDecode

private struct SimTokens {
    var text: String
    var spans: [TokenSpan]
    /// Token index where each word starts (word k starts at `wordStarts[k - 1]`).
    var wordStarts: [Int]
    /// Words of the text through token i (inclusive).
    var wordsThrough: [Int]
    var stop: String
}

/// The app's word count (`TextRules.wordCount`, internal to HunchDecode): words with a letter or digit, plus
/// CJK characters one word per 3.
private func simWordCount(_ text: String) -> Int {
    func isCJK(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x3040...0x30FF, 0x31F0...0x31FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF66...0xFF9F, 0x20000...0x323AF: return true
        default: return false
        }
    }
    var words = 0, cjk = 0, inWord = false
    for s in text.unicodeScalars {
        if isCJK(s) { cjk += 1; inWord = false }
        else if CharacterSet.whitespacesAndNewlines.contains(s) { inWord = false }
        else if CharacterSet.alphanumerics.contains(s) { if !inWord { words += 1 }; inWord = true }
    }
    return words + (cjk + 2) / 3
}

private func simTokens(_ record: ConfidenceRecord) -> SimTokens {
    let text = record.untrimmed ?? record.raw
    let bytes = Array(text.utf8)
    var offset = 0
    var starts: [Int] = [], through: [Int] = []
    var words = 0
    for (i, t) in record.tokens.enumerated() {
        let end = min(offset + t.bytes, bytes.count)
        let n = simWordCount(String(decoding: bytes[..<end], as: UTF8.self))
        if n > words { for _ in words..<n { starts.append(i) }; words = n }
        through.append(words)
        offset = end
    }
    return SimTokens(text: text, spans: record.tokens.map { TokenSpan(byteCount: $0.bytes, logProb: $0.lp) },
                     wordStarts: starts, wordsThrough: through, stop: record.stop)
}

/// One stop rule. Every rule keeps the app's start (7 words) and its running-mean check (−0.9); the extras
/// can only stop it sooner.
private struct LengthRule {
    var name: String
    var cap = 15
    /// Past the start: the tail's tokens (after word 7, with the new word's first token) must sum to at least this.
    var budget: Float?
    /// Running-mean bar for adding word k (k > 7), replacing −0.9 when higher.
    var risingMean: ((Int) -> Float)?
    /// Mean of the last `window` words' tokens (with the new word's first token) must be at least bar(k).
    var trailing: (window: Int, bar: (Int) -> Float)?
    /// Past `above` words, end at the last clause end at or after word `lowest`; none there: keep, or cut to `elseCap`.
    var clause: (above: Int, lowest: Int, elseCap: Int?)?
}

private let startWords = 7
private let threshold: Float = -0.9

/// Words the rule would show (0 = hidden by the floor).
private func simulate(_ t: SimTokens, rule: LengthRule, midWord: Bool) -> Int {
    let lps = t.spans.map(\.logProb)
    // 1. Writing: the check runs at the token that starts each new word past the start.
    var limitTokens = lps.count
    var total: Float = 0
    var stoppedByRule = false
    for (i, lp) in lps.enumerated() {
        let words = t.wordsThrough[i]
        let before = i == 0 ? 0 : t.wordsThrough[i - 1]
        if words > before, words > startWords {
            var ok = words <= rule.cap
            let mean = (total + lp) / Float(i + 1)
            if ok { ok = mean >= max(threshold, rule.risingMean?(words) ?? threshold) }
            if ok, let budget = rule.budget {
                let tailStart = t.wordStarts.count > startWords ? t.wordStarts[startWords] : lps.count
                let tail = lps[tailStart..<i].reduce(0, +) + lp
                ok = tail >= budget
            }
            if ok, let trailing = rule.trailing {
                let from = t.wordStarts[max(0, words - trailing.window - 1)]
                let slice = lps[from..<i] + [lp]
                ok = slice.reduce(0, +) / Float(slice.count) >= trailing.bar(words)
            }
            if !ok { limitTokens = i; stoppedByRule = true; break }
        }
        total += lp
    }
    var spans = Array(t.spans[..<limitTokens])
    let bytes = Array(t.text.utf8)
    var text = String(decoding: bytes[..<min(bytes.count, spans.reduce(0) { $0 + $1.byteCount })], as: UTF8.self)
    // 2. The app's drop trim (−1.5, one token, 2 words kept at least), then the cut back to a mean of −0.9.
    if let cut = ConfidenceTrim.trim(text: text, spans: spans, dropLogProb: DecodeConfig.defaultTrimDropLogProb,
                                     window: DecodeConfig.defaultTrimWindow, minWords: 2) {
        text = cut.text; spans = cut.spans; stoppedByRule = true
    }
    if let cut = ConfidenceTrim.cutBack(text: text, spans: spans, threshold: threshold, minWords: DynamicLength.appMinWords,
                                        room: nil, midWord: midWord) {
        text = cut.text; spans = cut.spans; stoppedByRule = true
    }
    var n = simWordCount(text)
    // 3. Clause ends: a long suggestion the rules cut ends where a clause ends.
    let natural = !stoppedByRule && limitTokens == t.spans.count && t.stop != "wordBudget"
    if let clause = rule.clause, n > clause.above, !natural {
        let ws = wordTexts(text)
        if !clauseEnd(ws[n - 1]) {
            if let m = (clause.lowest..<n).reversed().first(where: { clauseEnd(ws[$0 - 1]) }) { n = m }
            else if let cap = clause.elseCap { n = min(n, cap) }
            let keptTokens = n < t.wordStarts.count ? t.wordStarts[n] : t.spans.count
            spans = Array(t.spans[..<min(keptTokens, t.spans.count)])
        }
    }
    // 4. The floor hides what's left when it isn't confident enough.
    let mean = spans.isEmpty ? -99 : spans.reduce(0) { $0 + $1.logProb } / Float(spans.count)
    if mean < (midWord ? DecodeConfig.defaultMidWordMinMeanLogProb : DecodeConfig.defaultMinMeanLogProb) { return 0 }
    return n
}

/// Whitespace-separated pieces (good enough for clause ends; CJK text has none and never gets a clause cut).
private func wordTexts(_ text: String) -> [String] {
    let parts = text.split(whereSeparator: { $0.isWhitespace }).map(String.init).filter { simWordCount($0) > 0 }
    return parts + Array(repeating: "", count: max(0, simWordCount(text) - parts.count))
}

private func clauseEnd(_ word: String) -> Bool {
    var w = word
    while let l = w.last, "\"')]\u{201D}\u{2019}»".contains(l) { w.removeLast() }
    guard let last = w.last else { return false }
    return ".!?…,;:。！？，、；：".contains(last)
}

func runLengthSimCommand(_ args: [String]) -> Int32 {
    let parsed = ParsedArgs(args, valueOptions: ["--run", "--out", "--set"])
    guard let run = parsed.value("--run") else { printErr("usage: hunch-eval length-sim --run <suite run folder> [--out report.md]"); return ExitCode.usage }
    do {
        let judging = run + "/judging"
        guard let md = FileManager.default.contents(atPath: judging + "/moments.json"),
              let kd = FileManager.default.contents(atPath: judging + "/key.json") else { throw EvalError("no judging in \(run)") }
        let moments = try JSONDecoder().decode([BandMoment].self, from: md)
        let key = try JSONDecoder().decode([BandKeyEntry].self, from: kd)
        var probes: [String: ConfidenceRecord] = [:]
        for path in ["\(run)/candidate/confidence.jsonl", "\(run)/candidate-steer/confidence.jsonl"] {
            for p in (try? readProbes(path)) ?? [] { if let c = p.confidence { probes[p.caseID + "\u{1}" + p.before] = c } }
        }
        // Judges' step-0 words for each arm, after the same-start rule: band moment → arm → [per judge].
        var momentOf: [String: Int] = [:], armsOf: [String: [String]] = [:]
        for k in key {
            if k.label == "#" { momentOf["\(k.judge):\(k.moment)"] = k.arms.first.flatMap(Int.init) }
            else { armsOf["\(k.judge):\(k.moment):\(k.step ?? 0):\(k.label)"] = k.arms }
        }
        var accepts: [Int: [String: [Int]]] = [:]
        for judge in Set(key.map(\.judge)).sorted() {
            guard let text = try? String(contentsOfFile: "\(judging)/accept-\(judge).jsonl", encoding: .utf8) else { continue }
            let raw = text.split(separator: "\n").compactMap { try? JSONDecoder().decode(BandScore.self, from: Data($0.utf8)) }
            let (scores, _) = applySameStartRule(raw, texts: judgeCandidateTextsForSim(judging, judge: judge))
            for s in scores where (s.step ?? 0) == 0 {
                guard let m = momentOf["\(judge):\(s.moment)"], let arms = armsOf["\(judge):\(s.moment):0:\(s.label)"] else { continue }
                for arm in arms { accepts[m, default: [:]][arm, default: []].append(s.accept) }
            }
        }
        struct Item { var moment: BandMoment; var tokens: SimTokens; var midWord: Bool; var open: [Int]; var base: [Int] }
        var items: [Item] = []
        var missing = 0
        for m in moments {
            guard m.shown["candidate"] == true, let rec = probes[m.caseID + "\u{1}" + m.before],
                  let open = accepts[m.moment]?["candidate"] ?? (parsed.flags.contains("--lengths-only") ? [0] : nil), !open.isEmpty
            else { missing += 1; continue }
            items.append(Item(moment: m, tokens: simTokens(rec), midWord: !(m.before.last?.isWhitespace ?? true),
                              open: open, base: accepts[m.moment]?["baseline"] ?? []))
        }
        let rules: [LengthRule] = parsed.value("--set") == "rising" ? risingRules() : lengthRules()
        // Check: the app rule simulated from the open path against what the baseline arm really showed.
        let app = rules[0]
        var agree = 0, compared = 0
        var disagreements: [String] = []
        for m in moments where m.shown["candidate"] == true {
            guard let rec = probes[m.caseID + "\u{1}" + m.before], let baseText = m.texts["baseline"] else { continue }
            let simN = simulate(simTokens(rec), rule: app, midWord: !(m.before.last?.isWhitespace ?? true))
            let realN = m.shown["baseline"] == true ? simWordCount(baseText) : 0
            compared += 1
            if simN == realN { agree += 1 } else if disagreements.count < 15 {
                disagreements.append("- moment \(m.moment): sim \(simN) vs app \(realN) words: app \(baseText.debugDescription.prefix(110)) | open \((rec.untrimmed ?? rec.raw).debugDescription.prefix(110))")
            }
        }
        var out = "# Length gates, simulated on \((run as NSString).lastPathComponent)\n\n"
        out += "\(items.count) judged moments with the open arm shown (\(missing) skipped), \(items.first?.open.count ?? 0) judges each. "
        out += "Words taken are step 0 (as shown), averaged over judges; a rule's n-word prefix keeps min(taken, n).\n\n"
        out += "Check, the app's rule simulated from the open path vs the baseline arm's real suggestion: same word count at \(agree) of \(compared) moments.\n"
        out += disagreements.joined(separator: "\n") + "\n\n"
        func perMoment(_ rule: LengthRule) -> [(shown: Double, taken: Double, none: Double, n: Int)] {
            items.map { it in
                let n = simulate(it.tokens, rule: rule, midWord: it.midWord)
                let taken = it.open.map { Double(min($0, n)) }
                let mean = taken.reduce(0, +) / Double(taken.count)
                let none = Double(taken.filter { $0 == 0 }.count) / Double(taken.count)
                return (Double(n), mean, n == 0 ? 0 : none, n)
            }
        }
        let appRows = perMoment(app)
        out += "| rule | mean words shown | taken / suggestion | unused words shown | taken per word shown | shown, none taken | 1 | 2–4 | 5–7 | 8–9 | 10–12 | 13–15 | taken vs app [95 %] | unused vs app [95 %] |\n"
        out += "|---|---|---|---|---|---|---|---|---|---|---|---|---|---|\n"
        for rule in rules {
            let rows = perMoment(rule)
            let shownRows = rows.filter { $0.n > 0 }
            let shown = rows.map(\.shown).reduce(0, +) / Double(max(shownRows.count, 1))
            let taken = rows.map(\.taken).reduce(0, +) / Double(rows.count)
            let unused = rows.map { $0.shown - $0.taken }.reduce(0, +) / Double(rows.count)
            let perWord = rows.map(\.taken).reduce(0, +) / max(rows.map(\.shown).reduce(0, +), 1)
            let none = shownRows.map(\.none).reduce(0, +) / Double(max(shownRows.count, 1))
            func share(_ r: ClosedRange<Int>) -> String { String(format: "%.0f %%", 100 * Double(shownRows.filter { r.contains($0.n) }.count) / Double(max(shownRows.count, 1))) }
            let dTaken = pairedCI(zip(rows, appRows).map { $0.taken - $1.taken })
            let dUnused = pairedCI(zip(rows, appRows).map { ($0.shown - $0.taken) - ($1.shown - $1.taken) })
            out += "| \(rule.name) | " + String(format: "%.2f | %.2f | %.2f | %.2f | %.0f %%", shown, taken, unused, perWord, 100 * none)
                + " | \(share(1...1)) | \(share(2...4)) | \(share(5...7)) | \(share(8...9)) | \(share(10...12)) | \(share(13...99)) | \(dTaken) | \(dUnused) |\n"
        }
        if parsed.flags.contains("--per-moment") {
            out += "\n| moment | open words | " + rules.map(\.name).joined(separator: " | ") + " |\n"
            for it in items {
                out += "| \(it.moment.moment) | \(simWordCount(it.tokens.text)) | " + rules.map { String(simulate(it.tokens, rule: $0, midWord: it.midWord)) }.joined(separator: " | ") + " |\n"
            }
        }
        out += "\nUnused words shown = words shown minus words taken, per suggestion (the reading cost). Shares are of shown suggestions.\n"
        if let path = parsed.value("--out") { try out.write(toFile: path, atomically: true, encoding: .utf8) }
        printOut(out)
        return ExitCode.ok
    } catch {
        printErr("length-sim: \(error)")
        return ExitCode.failure
    }
}

private func pairedCI(_ diffs: [Double]) -> String {
    guard !diffs.isEmpty else { return "-" }
    let mean = diffs.reduce(0, +) / Double(diffs.count)
    var rng = SplitMix64(seed: 7)
    var means: [Double] = []
    for _ in 0..<2000 {
        var s = 0.0
        for _ in diffs.indices { s += diffs[Int(rng.next() % UInt64(diffs.count))] }
        means.append(s / Double(diffs.count))
    }
    means.sort()
    return String(format: "%+.2f [%+.2f, %+.2f]", mean, means[50], means[1949])
}

/// Each judge's lettered texts ("number:step:label" → text), as the report reads them.
private func judgeCandidateTextsForSim(_ dir: String, judge: Int) -> [String: String] {
    struct Line: Decodable { var moment: Int; var step: Int?; var candidates: [String: String] }
    var out: [String: String] = [:]
    for name in ["cands-\(judge).jsonl", "steer-\(judge).jsonl"] {
        guard let text = try? String(contentsOfFile: "\(dir)/cands/\(name)", encoding: .utf8) else { continue }
        for l in text.split(separator: "\n") {
            guard let o = try? JSONDecoder().decode(Line.self, from: Data(l.utf8)) else { continue }
            for (label, t) in o.candidates { out["\(o.moment):\(o.step ?? 0):\(label)"] = t }
        }
    }
    return out
}

private func ramp(_ points: [(Int, Float)]) -> (Int) -> Float {
    { k in
        guard let first = points.first else { return threshold }
        if k <= first.0 { return first.1 }
        for (a, b) in zip(points, points.dropFirst()) where k <= b.0 {
            return a.1 + (b.1 - a.1) * Float(k - a.0) / Float(b.0 - a.0)
        }
        return points.last!.1
    }
}

/// Rising floors on the running mean (the user, 2026-12-04: explore steeper curves before picking a path).
/// Word k (k > 7) is added only while the mean of all tokens so far is at least the curve at k.
private func risingRules() -> [LengthRule] {
    func f(_ v: Float) -> String { String(format: "%.1f", v).replacingOccurrences(of: "-", with: "−") }
    var rules = [LengthRule(name: "app (start 7, mean ≥ −0.9, cap 15)")]
    // Straight lines from −0.9 at word 7 to an end value at word 15.
    for end: Float in [-0.6, -0.5, -0.4, -0.3, -0.2, -0.1] {
        rules.append(LengthRule(name: "line −0.9@7 → \(f(end))@15", risingMean: ramp([(7, -0.9), (15, end)])))
    }
    // Steep early, then flat: reach the value by word 10 and hold it.
    for at10: Float in [-0.7, -0.6, -0.5, -0.4, -0.3] {
        rules.append(LengthRule(name: "early −0.9@7 → \(f(at10))@10, flat", risingMean: ramp([(7, -0.9), (10, at10)])))
    }
    // Step: one higher bar for every word past the start.
    for bar: Float in [-0.7, -0.6, -0.5, -0.4] {
        rules.append(LengthRule(name: "step \(f(bar)) from word 8", risingMean: ramp([(7, -0.9), (8, bar)])))
    }
    // Two-stage: early rise to word 10, then on to word 15.
    rules.append(LengthRule(name: "−0.9@7 → −0.6@10 → −0.3@15", risingMean: ramp([(7, -0.9), (10, -0.6), (15, -0.3)])))
    rules.append(LengthRule(name: "−0.9@7 → −0.5@10 → −0.2@15", risingMean: ramp([(7, -0.9), (10, -0.5), (15, -0.2)])))
    rules.append(LengthRule(name: "−0.9@7 → −0.7@10 → −0.1@15", risingMean: ramp([(7, -0.9), (10, -0.7), (15, -0.1)])))
    // For reference: the best recent-words gate and tail budget from the first pass.
    rules.append(LengthRule(name: "ref: last 3 words ≥ −0.7@8 → −0.3@15", trailing: (3, ramp([(8, -0.7), (15, -0.3)]))))
    rules.append(LengthRule(name: "ref: tail budget −2", budget: -2))
    return rules
}

private func lengthRules() -> [LengthRule] {
    func ramp(_ points: [(Int, Float)]) -> (Int) -> Float {
        { k in
            guard let first = points.first else { return threshold }
            if k <= first.0 { return first.1 }
            for (a, b) in zip(points, points.dropFirst()) where k <= b.0 {
                return a.1 + (b.1 - a.1) * Float(k - a.0) / Float(b.0 - a.0)
            }
            return points.last!.1
        }
    }
    var rules: [LengthRule] = [LengthRule(name: "app (start 7, mean ≥ −0.9, cap 15)")]
    for cap in [8, 9, 10, 12] { rules.append(LengthRule(name: "hard cap \(cap)", cap: cap)) }
    for b: Float in [-0.5, -1, -1.5, -2, -3, -4] { rules.append(LengthRule(name: "tail budget \(b)", budget: b)) }
    rules.append(LengthRule(name: "rising mean −0.9@7 −0.8@12 −0.6@15", risingMean: ramp([(7, -0.9), (12, -0.8), (15, -0.6)])))
    rules.append(LengthRule(name: "rising mean −0.9@7 −0.6@10 −0.3@15", risingMean: ramp([(7, -0.9), (10, -0.6), (15, -0.3)])))
    rules.append(LengthRule(name: "last 3 words ≥ −0.9@8 → −0.5@15", trailing: (3, ramp([(8, -0.9), (15, -0.5)]))))
    rules.append(LengthRule(name: "last 3 words ≥ −0.7@8 → −0.3@15", trailing: (3, ramp([(8, -0.7), (15, -0.3)]))))
    rules.append(LengthRule(name: "last 3 words ≥ −0.5@8 → −0.2@15", trailing: (3, ramp([(8, -0.5), (15, -0.2)]))))
    rules.append(LengthRule(name: "rising mean −0.7@8 −0.4@10 −0.2@15", risingMean: ramp([(7, -0.9), (8, -0.7), (10, -0.4), (15, -0.2)])))
    rules.append(LengthRule(name: "clause end past 9 (from 6), else keep", clause: (9, 6, nil)))
    rules.append(LengthRule(name: "clause end past 9 (from 6), else cap 9", clause: (9, 6, 9)))
    for b: Float in [-1, -1.5, -2, -3] {
        rules.append(LengthRule(name: "tail budget \(b) + clause end past 9", budget: b, clause: (9, 6, nil)))
    }
    return rules
}
