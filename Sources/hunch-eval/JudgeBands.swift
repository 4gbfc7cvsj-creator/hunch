// Judged acceptance on moments sampled across confidence bands (`eval/judging/acceptance-prompt.md`):
// blind Opus judges play the writer, write their own likely continuations first, then say how many
// words of each suggestion they'd take with Tab (any wording they'd happily send counts, so a
// suggestion whose start is right still earns its first words), and again after the writer typed
// one or two more letters of the real text (steering).
//
// Earlier rating pages sat almost only at confident moments, so judges never saw the borderline
// suggestions a floor decides about. Here the baseline's probe suggestions are binned by mean
// log-prob, including ones the floor hid (judges see the hidden text too, unlabelled, so closeness
// is known there), and the same number of moments is drawn from every band. Words accepted only
// count where the arm really showed the suggestion. Both arms answer the same moments; identical
// texts are merged so judges score them once. A few planted generic continuations check leniency.
import Foundation
import HunchCore

struct BandProbe: Decodable {
    var kind: String
    var caseID: String
    var moment: Int?
    var before: String
    var shown: String?
    var confidence: ConfidenceRecord?
}

enum ConfidenceBand: String, CaseIterable {
    case high = "≥ −0.5", mid = "−0.5 to −1.0", low = "−1.0 to −1.5", hidden = "< −1.5 or hidden"
    static func of(mean: Float?, shown: Bool) -> ConfidenceBand {
        guard shown, let m = mean else { return .hidden }
        if m >= -0.5 { return .high }
        if m >= -1.0 { return .mid }
        if m >= -1.5 { return .low }
        return .hidden
    }
}

/// One judge's lettered candidate: which arms (and steering step) it stands for.
struct BandKeyEntry: Codable { var judge: Int; var moment: Int; var step: Int?; var label: String; var arms: [String] }

struct BandMoment: Codable {
    var moment: Int
    var caseID: String
    /// Characters of the case's text before the caret (the field's own prefix not counted).
    var cut: Int
    var before: String
    var band: String
    /// Step 0 (as cut), then 1 and 2 (one and two more letters typed): arm → text judged.
    var texts: [String: String]
    var shown: [String: Bool]
    var steer: [SteerStep]?
    /// At the end of a finished message (the writer would send it as it is): no steering, no planted text.
    var finished: Bool?
    struct SteerStep: Codable {
        var step: Int; var cut: Int; var before: String; var texts: [String: String]; var shown: [String: Bool]
        /// Per arm, how the writer came to see the text (`SessionSteer.How`); nil in runs from before 2026-11-28.
        var how: [String: String]? = nil
    }
}

func readProbes(_ path: String) throws -> [BandProbe] {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { throw EvalError("cannot read \(path)") }
    return text.split(separator: "\n").compactMap { try? JSONDecoder().decode(BandProbe.self, from: Data($0.utf8)) }
        .filter { $0.kind == "probe" }
}

let plantedContinuations = [" and let me know if you have any questions.", " as soon as possible.", " if that makes sense.",
                            " and so on.", " for sure."]

private func judgedText(_ p: BandProbe?) -> String? {
    guard let p else { return nil }
    let t = p.shown ?? p.confidence?.raw
    return t.flatMap { $0.contains(where: { !$0.isWhitespace }) ? $0 : nil }
}

/// What the writer meant to type next from `cut`: the case's own text, up to 12 words (Chinese: 20
/// characters) or the end. Empty at the end of the message.
func meantText(_ text: String, from cut: Int) -> String {
    let rest = String(text.dropFirst(cut))
    if rest.unicodeScalars.contains(where: isHan) { return String(rest.prefix(20)) }
    let units = judgeUnits(rest)
    return units.prefix(12).joined()
}

private func isHan(_ u: Unicode.Scalar) -> Bool { (0x3400...0x9FFF).contains(u.value) || (0xF900...0xFAFF).contains(u.value) }

/// A suggestion's Tab units as judges count them: characters for Chinese, else words with their leading space.
func judgeUnits(_ text: String) -> [String] {
    if text.unicodeScalars.contains(where: isHan) { return text.filter { !$0.isWhitespace }.map(String.init) }
    var units: [String] = [], current = ""
    for ch in text {
        if ch.isWhitespace, current.contains(where: { !$0.isWhitespace }) { units.append(current); current = "" }
        current.append(ch)
    }
    if current.contains(where: { !$0.isWhitespace }) { units.append(current) }
    return units
}

/// How many Tab units two suggestions share from the start (same words, same punctuation).
func sharedUnits(_ a: String, _ b: String) -> Int {
    // A leading space stays part of the word: " ice" (a new word) isn't "ice" (the rest of a half-typed one).
    func norm(_ u: String) -> String { (u.first?.isWhitespace == true ? " " : "") + u.trimmingCharacters(in: .whitespacesAndNewlines) }
    let x = judgeUnits(a).map(norm), y = judgeUnits(b).map(norm)
    var k = 0
    while k < min(x.count, y.count), x[k] == y[k] { k += 1 }
    return k
}

/// The cut after `letters` more non-space characters of `text` (a space on the way is typed too);
/// nil when the text ends first.
func steerCut(_ text: String, from cut: Int, letters: Int) -> Int? {
    let chars = Array(text)
    var j = cut, n = 0
    while j < chars.count, n < letters {
        if !chars[j].isWhitespace { n += 1 }
        j += 1
    }
    return n == letters ? j : nil
}

private let judgeEncoder: JSONEncoder = {
    let e = JSONEncoder()
    e.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
    return e
}()

private func line<T: Encodable>(_ value: T) throws -> String { String(decoding: try judgeEncoder.encode(value), as: UTF8.self) }

/// Step 1 of the export: picks the moments, writes `moments.json` and the steering points
/// (`steer-points.json`, `{caseID, cut}` for one and two more letters) that each arm then probes.
/// Returns moments per band.
/// `differOnly`: only moments where the two arms' suggestions differ (a change that touches few
/// suggestions gets judged where it acts; rows then describe those moments, not all of them).
/// `early`: moments early in a line (words 1-3 on the caret's line, mid-word or at a word start; the
/// replay's `--early-probes`), drawn as a band of their own, "early", so the four confidence bands
/// stay as they were. They judge Auto's early-line bars (`EarlyLineFloor`).
func selectBandMoments(baseline: String, candidate: String, cases: [ReplayCase], out: String, perBand: Int,
                       finished: Int = 0, early: Int = 0, seed: UInt64 = 300, differOnly: Bool = false) throws -> [String: Int] {
    let a = try readProbes(baseline), b = try readProbes(candidate)
    let byCase = Dictionary(cases.map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x })
    var bIndex: [String: BandProbe] = [:]
    for p in b { bIndex[p.caseID + "\u{1}" + p.before] = p }
    var pools: [ConfidenceBand: [(BandProbe, BandProbe)]] = [:]
    var earlyPool: [(BandProbe, BandProbe)] = []
    for p in a {
        guard let q = bIndex[p.caseID + "\u{1}" + p.before], judgedText(p) != nil || judgedText(q) != nil,
              let c = byCase[p.caseID], c.surface != .code else { continue }
        if differOnly, judgedText(p) == judgedText(q) { continue }
        if early > 0, isEarlyLine(p.before, surface: c.surface) {
            earlyPool.append((p, q))
            continue
        }
        pools[ConfidenceBand.of(mean: p.confidence?.mean, shown: p.shown != nil), default: []].append((p, q))
    }
    var rng = SplitMix64(seed: seed)
    var moments: [BandMoment] = []
    var counts: [String: Int] = [:]
    var points: [[String: AnyEncodable]] = []
    let bands: [(name: String, quota: Int, pool: [(BandProbe, BandProbe)])] =
        ConfidenceBand.allCases.map { ($0.rawValue, perBand, pools[$0] ?? []) } + (early > 0 ? [(earlyBand, early, earlyPool)] : [])
    for band in bands {
        var pool = band.pool
        for i in stride(from: pool.count - 1, to: 0, by: -1) { pool.swapAt(i, Int(rng.next() % UInt64(i + 1))) }
        // One moment per case per band, so a long case can't fill a band.
        var seen = Set<String>()
        for (p, q) in pool where seen.count < band.quota && !seen.contains(p.caseID) {
            guard let c = byCase[p.caseID] else { continue }
            seen.insert(p.caseID)
            let n = moments.count
            var texts: [String: String] = [:]
            var shown: [String: Bool] = [:]
            for (arm, probe) in [("baseline", p), ("candidate", q)] {
                if let t = judgedText(probe) { texts[arm] = t; shown[arm] = probe.shown != nil }
            }
            // Every fourth moment gets a planted generic continuation (leniency check).
            if n % 4 == 0 { texts["planted"] = plantedContinuations[n / 4 % plantedContinuations.count] }
            let cut = p.before.count - (c.prefix ?? "").count
            var steer: [BandMoment.SteerStep] = []
            for step in 1...2 {
                guard let s = steerCut(c.text, from: cut, letters: step) else { continue }
                let before = (c.prefix ?? "") + String(c.text.prefix(s))
                steer.append(.init(step: step, cut: s, before: before, texts: [:], shown: [:]))
                points.append(["caseID": AnyEncodable(c.id), "cut": AnyEncodable(s)])
            }
            moments.append(BandMoment(moment: n + 1, caseID: c.id, cut: cut, before: p.before, band: band.name,
                                      texts: texts, shown: shown, steer: steer))
        }
        counts[band.name] = seen.count
    }
    // Finished messages: asked at the very end of the text, where the writer would send it as it is.
    // Text cut before an accepted suggestion isn't the end of the message, so those cases are left out.
    var ends = cases.filter { c in
        c.surface != .code && c.text.contains(where: { !$0.isWhitespace })
            && !(c.tags ?? []).contains(where: { $0 == "acceptedCut" || $0 == "cutViaLiveLog" })
    }
    for i in stride(from: ends.count - 1, to: 0, by: -1) { ends.swapAt(i, Int(rng.next() % UInt64(i + 1))) }
    for c in ends.prefix(finished) {
        let cut = c.text.count
        points.append(["caseID": AnyEncodable(c.id), "cut": AnyEncodable(cut)])
        moments.append(BandMoment(moment: moments.count + 1, caseID: c.id, cut: cut, before: (c.prefix ?? "") + c.text,
                                  band: "finished", texts: [:], shown: [:], steer: nil, finished: true))
    }
    counts["finished"] = min(finished, ends.count)
    try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
    try judgeEncoder.encode(moments).write(to: URL(fileURLWithPath: out + "/moments.json"))
    try judgeEncoder.encode(points).write(to: URL(fileURLWithPath: out + "/steer-points.json"))
    return counts
}

/// The judged band of early-line moments (`selectBandMoments(early:)`).
let earlyBand = "early line"

/// Words 1-3 on the caret's line, where Auto raises its bars.
func isEarlyLine(_ before: String, surface: SurfaceKind) -> Bool {
    (1...3).contains(TypedWords.onCurrentLine(before, surface: surface))
}

/// Step 2 of the export: adds each arm's steering suggestions (probes at `steer-points.json`) and writes
/// the judges' files: sets/set-N.jsonl, sets/writer.json, cands/cands-N.jsonl, cands/steer-N.jsonl, key.json.
func writeBandJudgeSets(dir: String, baselineSteer: String, candidateSteer: String, cases: [ReplayCase], judges: Int,
                        about: String, writerSamples: [String], seed: UInt64 = 300) throws {
    guard let data = FileManager.default.contents(atPath: dir + "/moments.json") else { throw EvalError("no \(dir)/moments.json") }
    var moments = try JSONDecoder().decode([BandMoment].self, from: data)
    let byCase = Dictionary(cases.map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x })
    var steerProbes: [String: [String: BandProbe]] = [:]   // arm → caseID+before → probe
    for (arm, path) in [("baseline", baselineSteer), ("candidate", candidateSteer)] {
        for p in try readProbes(path) { steerProbes[arm, default: [:]][p.caseID + "\u{1}" + p.before] = p }
    }
    for i in moments.indices {
        if moments[i].finished == true {
            for arm in ["baseline", "candidate"] {
                if let p = steerProbes[arm]?[moments[i].caseID + "\u{1}" + moments[i].before], let t = p.shown,
                   t.contains(where: { !$0.isWhitespace }) {
                    moments[i].texts[arm] = t
                    moments[i].shown[arm] = true
                }
            }
        }
        // Steering as the app steers (`SessionSteer`): the suggestion on screen before the letters (the
        // moment's, then the previous step's) types through when the letters match its start; only
        // otherwise (or for a refill) does the writer see a new request's result, the probe there.
        let surface = byCase[moments[i].caseID]?.surface ?? .unknown
        for arm in ["baseline", "candidate"] {
            var onScreen = moments[i].shown[arm] == true ? moments[i].texts[arm] : nil
            var from = moments[i].before
            for j in (moments[i].steer ?? []).indices {
                let step = moments[i].steer![j]
                let p = steerProbes[arm]?[moments[i].caseID + "\u{1}" + step.before]
                // Steering is what the writer sees: only shown suggestions.
                let fresh = p?.shown.flatMap { $0.contains(where: { !$0.isWhitespace }) ? $0 : nil }
                let typed = step.before.hasPrefix(from) ? String(step.before.dropFirst(from.count)) : ""
                let outcome = SessionSteer.step(before: from, shown: onScreen, typed: typed, fresh: fresh, surface: surface)
                moments[i].steer![j].texts[arm] = outcome.text
                moments[i].steer![j].shown[arm] = outcome.text == nil ? nil : true
                moments[i].steer![j].how = (moments[i].steer![j].how ?? [:]).merging([arm: outcome.how.rawValue]) { $1 }
                onScreen = outcome.text
                from = step.before
            }
        }
    }
    try judgeEncoder.encode(moments).write(to: URL(fileURLWithPath: dir + "/moments.json"))
    var hows: [String: [String: Int]] = [:]
    for m in moments { for s in m.steer ?? [] { for (arm, how) in s.how ?? [:] { hows[arm, default: [:]]["step\(s.step) \(how)", default: 0] += 1 } } }
    try judgeEncoder.encode(hows).write(to: URL(fileURLWithPath: dir + "/steer-how.json"))
    for (arm, counts) in hows.sorted(by: { $0.key < $1.key }) {
        printErr("steering \(arm): " + counts.sorted(by: { $0.key < $1.key }).map { "\($0.key) \($0.value)" }.joined(separator: ", "))
    }
    for sub in ["sets", "cands"] { try FileManager.default.createDirectory(atPath: "\(dir)/\(sub)", withIntermediateDirectories: true) }

    struct SetLine: Encodable { var moment: Int; var app: String; var place: String; var field: String; var on_screen: String; var typed_so_far: String; var meant: String }
    struct CandLine: Encodable { var moment: Int; var typed_so_far: String; var candidates: [String: String] }
    struct SteerLine: Encodable { var moment: Int; var step: Int; var typed_so_far: String; var meant: String; var candidates: [String: String] }
    // A finished message where neither arm showed anything has nothing to judge (both were right).
    let judged = moments.indices.filter { moments[$0].finished != true || !moments[$0].texts.isEmpty }
    var key: [BandKeyEntry] = []
    for judge in 1...judges {
        var jr = SplitMix64(seed: seed + UInt64(judge))
        var order = judged
        for i in stride(from: order.count - 1, to: 0, by: -1) { order.swapAt(i, Int(jr.next() % UInt64(i + 1))) }
        var setLines: [String] = [], candLines: [String] = [], steerLines: [String] = []
        /// Merges identical texts and letters them in a per-judge shuffled order.
        func letter(_ texts: [String: String], number: Int, step: Int) -> [String: String] {
            var groups: [String: [String]] = [:]
            for (arm, t) in texts { groups[t, default: []].append(arm) }
            var distinct = groups.keys.sorted()
            for i in stride(from: distinct.count - 1, to: 0, by: -1) { distinct.swapAt(i, Int(jr.next() % UInt64(i + 1))) }
            var out: [String: String] = [:]
            for (i, t) in distinct.enumerated() {
                let label = String(UnicodeScalar(UInt8(65 + i)))
                out[label] = t
                key.append(BandKeyEntry(judge: judge, moment: number, step: step, label: label, arms: groups[t]!.sorted()))
            }
            return out
        }
        for (slot, index) in order.enumerated() {
            let m = moments[index]
            let c = byCase[m.caseID]
            let number = slot + 1
            setLines.append(try line(SetLine(
                moment: number, app: c?.app ?? c?.surface.rawValue ?? "", place: c?.windowTitle ?? c?.domain ?? "",
                field: c?.fieldLabel ?? "", on_screen: String(ScreenMarker.strip(c?.screen ?? "").suffix(3000)), typed_so_far: m.before,
                meant: c.map { meantText($0.text, from: m.cut) } ?? "")))
            candLines.append(try line(CandLine(moment: number, typed_so_far: m.before, candidates: letter(m.texts, number: number, step: 0))))
            for s in m.steer ?? [] where !s.texts.isEmpty {
                steerLines.append(try line(SteerLine(moment: number, step: s.step, typed_so_far: s.before,
                                                     meant: c.map { meantText($0.text, from: s.cut) } ?? "",
                                                     candidates: letter(s.texts, number: number, step: s.step))))
            }
            // Which band moment this judge's number is.
            key.append(BandKeyEntry(judge: judge, moment: number, step: nil, label: "#", arms: [String(m.moment)]))
        }
        try (setLines.joined(separator: "\n") + "\n").write(toFile: "\(dir)/sets/set-\(judge).jsonl", atomically: true, encoding: .utf8)
        try (candLines.joined(separator: "\n") + "\n").write(toFile: "\(dir)/cands/cands-\(judge).jsonl", atomically: true, encoding: .utf8)
        try (steerLines.joined(separator: "\n") + "\n").write(toFile: "\(dir)/cands/steer-\(judge).jsonl", atomically: true, encoding: .utf8)
    }
    try judgeEncoder.encode(key).write(to: URL(fileURLWithPath: dir + "/key.json"))
    let writer: [String: AnyEncodable] = ["about": AnyEncodable(about), "samples": AnyEncodable(writerSamples)]
    try judgeEncoder.encode(writer).write(to: URL(fileURLWithPath: "\(dir)/sets/writer.json"))
}

struct BandJudgeScores {
    /// Per arm: band moment number → ratio parts (one part per judge). Finished-message moments are kept
    /// out of these and counted on their own.
    /// words: words accepted with Tab as cut (0 where the arm showed nothing);
    /// steerWords: the most words accepted at the cut or after one or two more letters;
    /// useful: share of judges taking at least one word as cut; closeness: 1–5 of the text judged
    /// (hidden ones included, so it reads the suggestion's quality; an arm with no text scores 1);
    /// shownUnused: shown but no word taken (a glance spent for nothing; lower is better).
    var words: [String: [String: RatioParts]] = [:]
    var steerWords: [String: [String: RatioParts]] = [:]
    var useful: [String: [String: RatioParts]] = [:]
    var closeness: [String: [String: RatioParts]] = [:]
    var shownUnused: [String: [String: RatioParts]] = [:]
    /// committed: of the words taken as cut, those that say something specific (what the writer meant)
    /// rather than only keeping their options open: the "it knew what I meant" part (0 where hidden).
    var committed: [String: [String: RatioParts]] = [:]
    var committedJudges = 0
    /// Finished messages: showed anything at all (lower is better; no judges needed), and words the
    /// judges would still add before sending.
    var finishedShown: [String: [String: RatioParts]] = [:]
    var finishedWords: [String: [String: RatioParts]] = [:]
    var bands: [String: String] = [:]
    var judgesDone = 0
    var steerJudgesDone = 0
    var plantedAccepted = RatioParts(num: 0, den: 0)
    /// Same-start rule: scores raised because a candidate with the same opening words got more of them.
    var prefixRaised = 0
    var scored = 0
    /// Per judge, moment number, step and label: the judge's reason (for the examples).
    var reasons: [String: String] = [:]
}

struct BandScore: Decodable { var moment: Int; var step: Int?; var label: String; var accept: Int; var committed: Int?; var closeness: Int; var reason: String? }

/// Each judge's lettered texts: "number:step:label" → text, from the files the judge was given.
private func judgeCandidateTexts(_ dir: String, judge: Int) -> [String: String] {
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

/// The same-start rule (a word's fate never depends on the words after it): when two candidates at the
/// same moment and step share their first k words and the judge took j of them in one, the other gets at
/// least min(k, j). Returns the scores with `accept` raised and how many were raised.
func applySameStartRule(_ scores: [BandScore], texts: [String: String]) -> ([BandScore], Int) {
    var out = scores, raised = 0
    let groups = Dictionary(grouping: scores.indices, by: { "\(scores[$0].moment):\(scores[$0].step ?? 0)" })
    for (_, idx) in groups {
        for i in idx {
            let s = scores[i]
            guard let t = texts["\(s.moment):\(s.step ?? 0):\(s.label)"] else { continue }
            var best = s.accept
            for j in idx where j != i {
                guard let u = texts["\(scores[j].moment):\(scores[j].step ?? 0):\(scores[j].label)"] else { continue }
                best = max(best, min(sharedUnits(t, u), scores[j].accept))
            }
            if best > s.accept { out[i].accept = best; raised += 1 }
        }
    }
    return (out, raised)
}

/// Reads the judges' accept-N.jsonl and steer-scores-N.jsonl back through the key.
func readBandJudging(_ dir: String) throws -> BandJudgeScores {
    var scores = BandJudgeScores()
    guard let keyData = FileManager.default.contents(atPath: dir + "/key.json"),
          let momentsData = FileManager.default.contents(atPath: dir + "/moments.json") else { return scores }
    let key = try JSONDecoder().decode([BandKeyEntry].self, from: keyData)
    let moments = try JSONDecoder().decode([BandMoment].self, from: momentsData)
    let byID = Dictionary(moments.map { (String($0.moment), $0) }, uniquingKeysWith: { a, _ in a })
    for m in moments { scores.bands[String(m.moment)] = m.band }
    // Finished messages: did the arm show anything? (No judges needed.)
    for m in moments where m.finished == true {
        for arm in ["baseline", "candidate"] {
            scores.finishedShown[arm, default: [:]][String(m.moment)] = RatioParts(num: m.shown[arm] == true ? 1 : 0, den: 1)
        }
    }
    var momentOf: [String: String] = [:]   // "judge:number" → band moment
    var armsOf: [String: [String]] = [:]   // "judge:number:step:label" → arms
    for k in key {
        if k.label == "#" { momentOf["\(k.judge):\(k.moment)"] = k.arms.first } else { armsOf["\(k.judge):\(k.moment):\(k.step ?? 0):\(k.label)"] = k.arms }
    }
    func read(_ path: String) -> [BandScore]? {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        return text.split(separator: "\n").compactMap { try? JSONDecoder().decode(BandScore.self, from: Data($0.utf8)) }
    }
    for judge in Set(key.map(\.judge)).sorted() {
        guard let rawNow = read("\(dir)/accept-\(judge).jsonl") else { continue }
        scores.judgesDone += 1
        let rawSteer = read("\(dir)/steer-scores-\(judge).jsonl")
        if rawSteer != nil { scores.steerJudgesDone += 1 }
        let texts = judgeCandidateTexts(dir, judge: judge)
        let (now, r1) = applySameStartRule(rawNow, texts: texts)
        let (steerFixed, r2) = applySameStartRule(rawSteer ?? [], texts: texts)
        let steer = rawSteer == nil ? nil : steerFixed
        scores.prefixRaised += r1 + r2
        scores.scored += now.count + (steer?.count ?? 0)
        // Per band moment and arm: words at step 0, best words over steps, closeness.
        var nowWords: [String: [String: Int]] = [:], best: [String: [String: Int]] = [:], close: [String: [String: Int]] = [:]
        var nowCommitted: [String: [String: Int]] = [:]
        let hasCommitted = now.contains { $0.committed != nil }
        if hasCommitted { scores.committedJudges += 1 }
        for s in now + (steer ?? []) {
            let step = s.step ?? 0
            if let reason = s.reason { scores.reasons["\(judge):\(s.moment):\(step):\(s.label)"] = reason }
            guard let moment = momentOf["\(judge):\(s.moment)"], let arms = armsOf["\(judge):\(s.moment):\(step):\(s.label)"],
                  let m = byID[moment] else { continue }
            for arm in arms {
                if arm == "planted" {
                    scores.plantedAccepted.num += s.accept >= 1 ? 1 : 0
                    scores.plantedAccepted.den += 1
                    continue
                }
                let shown = step == 0 ? (m.shown[arm] ?? false) : true
                let words = shown ? max(0, s.accept) : 0
                if step == 0 {
                    nowWords[moment, default: [:]][arm] = words
                    nowCommitted[moment, default: [:]][arm] = shown ? min(words, max(0, s.committed ?? 0)) : 0
                    close[moment, default: [:]][arm] = s.closeness
                }
                best[moment, default: [:]][arm] = max(best[moment]?[arm] ?? 0, words)
            }
        }
        for m in moments {
            let id = String(m.moment)
            for arm in ["baseline", "candidate"] {
                func add(_ table: inout [String: [String: RatioParts]], _ value: Double) {
                    table[arm, default: [:]][id, default: RatioParts(num: 0, den: 0)].num += value
                    table[arm, default: [:]][id, default: RatioParts(num: 0, den: 0)].den += 1
                }
                let w = nowWords[id]?[arm] ?? 0
                if m.finished == true {
                    add(&scores.finishedWords, Double(w))
                    continue
                }
                add(&scores.words, Double(w))
                add(&scores.useful, w >= 1 ? 1 : 0)
                add(&scores.steerWords, Double(max(w, best[id]?[arm] ?? 0)))
                add(&scores.closeness, Double(close[id]?[arm] ?? 1))
                add(&scores.shownUnused, (m.shown[arm] ?? false) && w == 0 ? 1 : 0)
                if hasCommitted { add(&scores.committed, Double(nowCommitted[id]?[arm] ?? 0)) }
            }
        }
    }
    return scores
}

/// A few moments where the arms differ most in the judges' words, both ways, with every judge's reason:
/// a quick check that the judges think like the writer (`judging/examples.md`).
func bandExamples(_ dir: String, scores: BandJudgeScores, perSide: Int = 4) -> String {
    guard let keyData = FileManager.default.contents(atPath: dir + "/key.json"),
          let momentsData = FileManager.default.contents(atPath: dir + "/moments.json"),
          let key = try? JSONDecoder().decode([BandKeyEntry].self, from: keyData),
          let moments = try? JSONDecoder().decode([BandMoment].self, from: momentsData) else { return "" }
    func mean(_ arm: String, _ id: String) -> Double? {
        guard let p = scores.words[arm]?[id], p.den > 0 else { return nil }
        return p.num / p.den
    }
    let diffs: [(BandMoment, Double)] = moments.compactMap { m in
        let id = String(m.moment)
        guard m.finished != true, let a = mean("baseline", id), let b = mean("candidate", id) else { return nil }
        return (m, b - a)
    }
    let better: [(BandMoment, Double)] = Array(diffs.filter { $0.1 >= 1 }.sorted { $0.1 > $1.1 }.prefix(perSide))
    let worse: [(BandMoment, Double)] = Array(diffs.filter { $0.1 <= -1 }.sorted { $0.1 < $1.1 }.prefix(perSide))
    let picks = better + worse
    var md = "# Example moments: where the arms differ most (judges' words as cut)\n\n"
    for (m, d) in picks {
        let id = String(m.moment)
        md += String(format: "## Moment %@ (%@), candidate − baseline %+.1f words\n\n", id, m.band, d)
        let typed: String = String(m.before.suffix(90)).replacingOccurrences(of: "\n", with: "⏎")
        md += "typed: …`" + typed + "`\n\n"
        for arm in ["baseline", "candidate"] {
            let text: String = m.texts[arm].map { "\"" + $0 + "\"" } ?? "(nothing)"
            let hidden: String = m.shown[arm] == true ? "" : " (hidden)"
            md += "- **" + arm + "**: " + text + hidden + "\n"
            for judge in 1...max(1, scores.judgesDone) {
                let numberEntry: BandKeyEntry? = key.first { $0.judge == judge && $0.label == "#" && $0.arms.first == id }
                guard let number = numberEntry?.moment else { continue }
                let labelEntry: BandKeyEntry? = key.first { $0.judge == judge && $0.moment == number && ($0.step ?? 0) == 0 && $0.arms.contains(arm) }
                guard let label = labelEntry?.label, let reason = scores.reasons["\(judge):\(number):0:\(label)"] else { continue }
                md += "  - j\(judge): " + reason + "\n"
            }
        }
        md += "\n"
    }
    return md
}
