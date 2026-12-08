// The realistic typist for `replay` (`--typist real`), fitted to real use by `fit-typist`.
//
// The perfect typist sees every suggestion the instant it exists and takes every right word. Real
// use (the live log, 2026-11-25 → 27) looks different: a suggestion only shows after the typing
// pause and the model's latency, so many arrive after the next key and are dropped; and whether a
// shown suggestion gets taken depends on how much of it turns out right (one right word: about a
// quarter of the time; four: nearly always). After a take, people often type the rest themselves.
// This typist replays a case on an event clock with key gaps drawn from the typing samples and
// takes words with the curve fitted to the live log. Seeded: two seeds are two runs.
import CryptoKit
import Foundation
import HunchCore
import HunchEngine
import HunchPrompt
import HunchSession
import HunchText

// MARK: - The fit

struct TypistFit: Codable, Sendable {
    var created: String
    /// What it was fitted on (files, date range, row counts).
    var source: String
    /// Next-key gaps in ms by what came before the key: "in" (inside a word), "word" (after a space),
    /// "punct" (after punctuation). Each is a sample of real gaps (accept keys and backspaces excluded).
    var gaps: [String: [Double]]
    /// Per message: its median in-word gap over the overall median (how fast that message was typed).
    var speedFactors: [Double]
    /// Median in-word gap: the cost of one key, for net time saved.
    var keyMs: Double
    /// P(take | n right words) = σ(acceptA + acceptB · min(n, 6)).
    var acceptA: Double
    var acceptB: Double
    /// Observed takes per number of right words ("1": [shown, taken]), for the report.
    var observed: [String: [Int]]
    /// Shortest take worth a key (5th percentile of characters taken).
    var minAcceptChars: Int
    /// After taking a word, the chance of taking the next right one too (else the rest is typed).
    var continueProb: Double
    /// Reading cost of one shown suggestion, for net time saved.
    var readCostMs: Double

    func acceptProbability(units: Int, chars: Int) -> Double {
        guard units > 0, chars >= minAcceptChars else { return 0 }
        return 1 / (1 + exp(-(acceptA + acceptB * Double(min(units, 6)))))
    }

    static func load(_ path: String) throws -> TypistFit {
        guard let data = FileManager.default.contents(atPath: path) else { throw EvalError("cannot read typist fit \(path)") }
        return try JSONDecoder().decode(TypistFit.self, from: data)
    }
}

/// The right run of a suggestion: how many of its word units (as the accept key takes them) lie
/// inside its first `matched` characters, and how many characters those are.
func rightRun(_ suggestion: String, matched: Int, options: WordUnitOptions = WordUnitOptions()) -> (units: Int, chars: Int) {
    var rest = Substring(suggestion)
    var units = 0, chars = 0
    while true {
        let unit = WordUnits.next(in: String(rest), options: options)
        guard !unit.isEmpty, unit.contains(where: { !$0.isWhitespace }), chars + unit.count <= matched else { break }
        units += 1
        chars += unit.count
        rest = rest.dropFirst(unit.count)
    }
    return (units, chars)
}

/// The same, against the text that really comes next (the replay's target).
func rightRun(_ suggestion: String, next: Substring, options: WordUnitOptions = WordUnitOptions()) -> (units: Int, chars: Int) {
    let common = zip(suggestion, next).prefix { $0 == $1 }.count
    return rightRun(suggestion, matched: common, options: options)
}

enum GapClass {
    static func of(_ previous: Character?) -> String {
        guard let p = previous else { return "word" }
        if p.isWhitespace { return "word" }
        if p.isLetter || p.isNumber { return "in" }
        return "punct"
    }
}

/// Logistic regression of y on x (two parameters), by Newton's method.
func fitLogistic(_ points: [(x: Double, y: Bool)]) -> (a: Double, b: Double) {
    var a = 0.0, b = 0.0
    for _ in 0..<50 {
        var ga = 0.0, gb = 0.0, haa = 0.0, hab = 0.0, hbb = 0.0
        for (x, y) in points {
            let p = 1 / (1 + exp(-(a + b * x)))
            let r = (y ? 1 : 0) - p
            ga += r; gb += r * x
            let w = p * (1 - p)
            haa += w; hab += w * x; hbb += w * x * x
        }
        let det = haa * hbb - hab * hab
        guard abs(det) > 1e-12 else { break }
        let da = (hbb * ga - hab * gb) / det, db = (haa * gb - hab * ga) / det
        a += da; b += db
        if abs(da) + abs(db) < 1e-9 { break }
    }
    return (a, b)
}

struct LiveSuggestionRow {
    var at: String
    var app: String
    var site: String?
    var config: String
    var suggestion: String
    var acceptedChars: Int
    var accepts: Int
    var typedAlongChars: Int
    var chars: Int
    var meanLogProb: Double?
}

struct LiveTypingRow { var at: String; var app: String; var config: String; var keys: Int }

func readLiveLog(_ path: String) throws -> (suggestions: [LiveSuggestionRow], typing: [LiveTypingRow]) {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { throw EvalError("cannot read \(path)") }
    var s: [LiveSuggestionRow] = [], t: [LiveTypingRow] = []
    for line in text.split(separator: "\n") {
        guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
        let at = o["at"] as? String ?? "", app = o["app"] as? String ?? "", config = o["config"] as? String ?? ""
        switch o["kind"] as? String {
        case "suggestion":
            guard let text = o["suggestion"] as? String else { continue }
            s.append(LiveSuggestionRow(at: at, app: app, site: o["site"] as? String, config: config, suggestion: text,
                                       acceptedChars: o["acceptedChars"] as? Int ?? 0, accepts: o["accepts"] as? Int ?? 0,
                                       typedAlongChars: o["typedAlongChars"] as? Int ?? 0, chars: o["chars"] as? Int ?? text.count,
                                       meanLogProb: o["meanLogProb"] as? Double))
        case "typing":
            t.append(LiveTypingRow(at: at, app: app, config: config, keys: o["keys"] as? Int ?? 0))
        default: continue
        }
    }
    return (s, t)
}

struct TypingSample: Decodable {
    struct Key: Decodable { var d: Double; var c: String }
    var app: String
    var final: String
    var typed: String?
    var capturedAt: String
    var surface: String?
    var keys: [Key]
}

func readTypingSamples(_ path: String) -> [TypingSample] {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
    return text.split(separator: "\n").compactMap { try? JSONDecoder().decode(TypingSample.self, from: Data($0.utf8)) }
}

/// Fits the typist. `since`/`until` (ISO strings) limit the live rows used for the accept curve, so
/// it can be fitted on one period and checked on another.
func fitTypist(live: [LiveSuggestionRow], samples: [TypingSample], since: String?, until: String?,
               source: String) -> TypistFit {
    var rng = SplitMix64(seed: 11)
    // Key gaps.
    var gaps: [String: [Double]] = ["in": [], "word": [], "punct": []]
    var medians: [Double] = []
    for sample in samples {
        var inWord: [Double] = []
        for i in 1..<max(1, sample.keys.count) {
            let a = sample.keys[i - 1], b = sample.keys[i]
            // Accept keys and backspaces carry reading and fixing time, not typing.
            guard ![a.c, b.c].contains(where: { $0 == "\t" || $0 == "\u{8}" || $0.count != 1 }) else { continue }
            let gap = b.d - a.d
            guard gap > 0, gap < 20_000 else { continue }
            let cls = GapClass.of(a.c.first)
            gaps[cls, default: []].append(gap)
            if cls == "in" { inWord.append(gap) }
        }
        if inWord.count >= 8 { medians.append(median(inWord)) }
    }
    let overall = median(gaps["in"] ?? [150])
    for key in gaps.keys {
        // Keep the file small: at most 3,000 gaps per class, sampled.
        var all = gaps[key] ?? []
        if all.count > 3000 {
            for i in stride(from: all.count - 1, to: 0, by: -1) { all.swapAt(i, Int(rng.next() % UInt64(i + 1))) }
            all = Array(all.prefix(3000))
        }
        gaps[key] = all.sorted()
    }
    // Accept curve: per shown suggestion, its right run (taken + typed along) and whether any of it was taken.
    let rows = live.filter { r in (since.map { r.at >= $0 } ?? true) && (until.map { r.at < $0 } ?? true) }
    var points: [(x: Double, y: Bool)] = []
    var observed: [String: [Int]] = [:]
    var taken: [Int] = []
    var continues = 0, stops = 0
    for r in rows {
        let run = rightRun(r.suggestion, matched: r.acceptedChars + r.typedAlongChars)
        let units = r.accepts > 0 ? max(run.units, rightRun(r.suggestion, matched: r.acceptedChars).units) : run.units
        guard units > 0 else { continue }
        let x = min(units, 6)
        points.append((Double(x), r.accepts > 0))
        observed[String(x), default: [0, 0]][0] += 1
        if r.accepts > 0 {
            observed[String(x), default: [0, 0]][1] += 1
            taken.append(r.acceptedChars)
            // Words taken vs right words available: each taken word after the first is a "go on";
            // stopping with right words left is a "stop" (runs taken to the end are censored).
            let took = max(1, rightRun(r.suggestion, matched: r.acceptedChars).units)
            continues += took - 1
            if units > took { stops += 1 }
        }
    }
    let (a, b) = fitLogistic(points)
    let sortedTaken = taken.sorted()
    let minChars = sortedTaken.isEmpty ? 1 : sortedTaken[Int(Double(sortedTaken.count - 1) * 0.05)]
    return TypistFit(created: ISO8601DateFormatter().string(from: Date()),
                     source: source + " | accept rows \(rows.count) (\(since ?? "start") → \(until ?? "end"))",
                     gaps: gaps, speedFactors: medians.map { $0 / overall }.sorted(), keyMs: overall,
                     acceptA: a, acceptB: b, observed: observed, minAcceptChars: max(1, minChars),
                     continueProb: continues + stops > 0 ? Double(continues) / Double(continues + stops) : 1,
                     readCostMs: 150)
}

func median(_ values: [Double]) -> Double {
    guard !values.isEmpty else { return 0 }
    let s = values.sorted()
    return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
}

func quantile(_ sorted: [Double], _ q: Double) -> Double {
    guard !sorted.isEmpty else { return 0 }
    return sorted[min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * q).rounded())))]
}

func typistFitReport(_ fit: TypistFit) -> String {
    var out = "# Fitted typist\n\n\(fit.source)\n\n## Key gaps (ms)\n\n| before the key | n | p10 | p50 | p90 | p99 |\n|---|---|---|---|---|---|\n"
    for key in ["in", "word", "punct"] {
        let g = fit.gaps[key] ?? []
        out += "| \(key) | \(g.count) | \(Int(quantile(g, 0.1))) | \(Int(quantile(g, 0.5))) | \(Int(quantile(g, 0.9))) | \(Int(quantile(g, 0.99))) |\n"
    }
    let sf = fit.speedFactors
    out += String(format: "\nOne key (median in-word gap): %.0f ms. Message speed factor p10/p50/p90: %.2f / %.2f / %.2f (%d messages).\n",
                  fit.keyMs, quantile(sf, 0.1), quantile(sf, 0.5), quantile(sf, 0.9), sf.count)
    out += "\n## Taking a shown suggestion\n\n| right words | shown | taken | observed | fitted |\n|---|---|---|---|---|\n"
    for n in 1...6 {
        let o = fit.observed[String(n)] ?? [0, 0]
        let p = 1 / (1 + exp(-(fit.acceptA + fit.acceptB * Double(n))))
        out += String(format: "| %d%@ | %d | %d | %@ | %.2f |\n", n, n == 6 ? "+" : "", o[0], o[1],
                      o[0] > 0 ? String(format: "%.2f", Double(o[1]) / Double(o[0])) : "–", p)
    }
    out += String(format: "\nσ(%.2f + %.2f·words). Shortest take: %d characters. Go on to the next right word after a take: %.2f. Reading cost per shown suggestion: %.0f ms (fixed, not fitted).\n",
                  fit.acceptA, fit.acceptB, fit.minAcceptChars, fit.continueProb, fit.readCostMs)
    return out
}

/// `fit-typist [--live f] [--samples f] [--since D] [--until D] [--out f]`
func runFitTypistCommand(_ args: [String]) -> Int32 {
    let parsed = ParsedArgs(args, valueOptions: ["--live", "--samples", "--since", "--until", "--out"])
    let logs = NSHomeDirectory() + "/Library/Logs/Hunch/"
    let livePath = parsed.value("--live") ?? logs + "live-outcomes.jsonl"
    let samplesPath = parsed.value("--samples") ?? logs + "typing-samples.jsonl"
    let out = parsed.value("--out") ?? "eval/local/real-world/typist-fit.json"
    do {
        let live = try readLiveLog(livePath)
        let samples = readTypingSamples(samplesPath)
        let fit = fitTypist(live: live.suggestions, samples: samples, since: parsed.value("--since"),
                            until: parsed.value("--until"),
                            source: "live \(live.suggestions.count) suggestions, typing samples \(samples.count)")
        try FileManager.default.createDirectory(atPath: (out as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(fit).write(to: URL(fileURLWithPath: out))
        let report = typistFitReport(fit)
        try report.write(toFile: (out as NSString).deletingPathExtension + ".md", atomically: true, encoding: .utf8)
        printOut(report)
        printErr("fit: \(out)")
        return ExitCode.ok
    } catch {
        printErr("fit-typist: \(error)")
        return ExitCode.failure
    }
}

// MARK: - Settings as the app has them

/// The live log's config id for these settings (the same hash as the app's `OutcomeLog`), so a replay
/// can say which logged period's setup it matches.
func liveConfigID(_ s: HunchSettings) -> String {
    struct ConfigKey: Encodable {
        var engine: String
        var model: String?
        var length: String
        var decode: DecodeConfig
        var framerOverrides: [String: String]
        var learning: Bool
        var learningStrength: Float
        var styleExamples: Bool
        var screenContext: Bool
        var pauseMs: Int
        var minWords: Int
        var customInstructions: Bool
    }
    let key = ConfigKey(engine: s.engine.rawValue, model: s.activeModel?.relativePath, length: s.length.rawValue,
                        decode: s.decode, framerOverrides: s.framerOverrides, learning: s.learning.enabled,
                        learningStrength: s.learning.strength, styleExamples: s.learning.styleExamplesEnabled,
                        screenContext: s.screenContextEnabled, pauseMs: s.suggestionPauseMs,
                        minWords: s.minWordsBeforeSuggesting, customInstructions: !s.customInstructions.isEmpty)
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let digest = SHA256.hash(data: (try? encoder.encode(key)) ?? Data())
    return digest.prefix(4).map { String(format: "%02x", $0) }.joined()
}

func loadSettings(_ path: String) throws -> HunchSettings {
    guard let data = FileManager.default.contents(atPath: path) else { throw EvalError("cannot read settings \(path)") }
    return try JSONDecoder().decode(HunchSettings.self, from: data)
}

enum RealTypistArgs {
    static let options: Set<String> = ["--typist", "--typist-seeds", "--pause", "--settings", "--min-words", "--early-line"]
    static let usage = "[--typist perfect|real[=fit.json]] [--typist-seeds 1,2] [--pause ms] [--settings settings.json] [--min-words 2|auto] [--early-line r1,r2,r3,m1,m2,m3]"

    static func apply(_ parsed: ParsedArgs, to options: inout ReplayOptions) throws {
        if let path = parsed.value("--settings") {
            let s = try loadSettings(path)
            options.settings = s
            options.pauseMs = s.suggestionPauseMs
            options.minWords = s.minWordsBeforeSuggesting
            printErr("settings \(path): live config id \(liveConfigID(s)) (pause \(s.suggestionPauseMs) ms)")
        }
        if let value = parsed.value("--typist"), value != "perfect" {
            guard value.hasPrefix("real") else { throw EvalError("--typist takes perfect or real[=fit.json]") }
            let path = value.hasPrefix("real=") ? String(value.dropFirst(5)) : "eval/local/real-world/typist-fit.json"
            options.realTypist = try TypistFit.load(path)
        }
        if let seeds = parsed.value("--typist-seeds") {
            options.typistSeeds = seeds.split(separator: ",").compactMap { UInt64($0) }
            guard !options.typistSeeds.isEmpty else { throw EvalError("--typist-seeds takes a list like 1,2") }
        }
        if let pause = parsed.value("--pause") {
            guard let ms = Int(pause), ms >= 0 else { throw EvalError("--pause takes milliseconds") }
            options.pauseMs = ms
        }
        if let words = parsed.value("--min-words") {
            if words == "auto" {
                options.minWords = HunchSettings.autoStartWords
            } else {
                guard let n = Int(words), n >= 0 else { throw EvalError("--min-words takes a whole number or auto") }
                options.minWords = n
            }
        }
        // Auto's early-line bars (`EarlyLineTuning`): word-start raises for words 1-3, then mid-word
        // floors for words 1-3. Turns Auto on; a later `--min-words` in the same args still wins.
        if let raw = parsed.value("--early-line") {
            let v = raw.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard v.count == 6 else { throw EvalError("--early-line takes six numbers: r1,r2,r3,m1,m2,m3") }
            var t = EarlyLineTuning()
            (t.raise1, t.raise2, t.raise3, t.midWord1, t.midWord2, t.midWord3) = (v[0], v[1], v[2], v[3], v[4], v[5])
            options.earlyLine = t
            if parsed.value("--min-words") == nil { options.minWords = HunchSettings.autoStartWords }
        }
    }
}

// MARK: - Replaying one case

/// Stable per-case seed (Swift's `hashValue` changes per process).
func stableSeed(_ text: String, _ seed: UInt64) -> UInt64 {
    var h: UInt64 = 0xcbf29ce484222325
    for b in text.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
    return h ^ (seed &* 0x9E3779B97F4A7C15)
}

struct GapSampler {
    let fit: TypistFit
    let speed: Double
    var rng: SplitMix64

    init(fit: TypistFit, seed: UInt64) {
        self.fit = fit
        rng = SplitMix64(seed: seed)
        let sf = fit.speedFactors
        speed = sf.isEmpty ? 1 : sf[Int(rng.next() % UInt64(sf.count))]
    }

    mutating func uniform() -> Double { Double(rng.next() >> 11) / Double(1 << 53) }

    mutating func gap(after previous: Character?) -> Double {
        let pool = fit.gaps[GapClass.of(previous)] ?? fit.gaps["in"] ?? [150]
        guard !pool.isEmpty else { return 150 * speed }
        return pool[Int(rng.next() % UInt64(pool.count))] * speed
    }
}

/// One case on an event clock (see the file comment). Requests go out as in `replayOne` (no ghost
/// showing, enough words), but a key within the pause cancels one before the model sees it, and a
/// result shows only if it came before the next key or the keys since are its first characters.
func realReplayOne(_ replayCase: ReplayCase, profile: ReplayProfile, model: String, engine: LocalCompletionEngine,
                   recorder: RecordingSearch, counter: RequestCounter, decode: DecodeConfig, pool: [StyleSnippet],
                   classifier: DefaultAIVoiceClassifier, minWords: Int, phrases: PhraseSource?, fit: TypistFit,
                   pauseMs: Int, seed: UInt64) async -> (ReplayCaseResult, [ReplayEvent]) {
    var typist = Typist(prefix: replayCase.prefix ?? "", text: replayCase.text)
    var clock = GapSampler(fit: fit, seed: stableSeed(replayCase.id, seed))
    var result = ReplayCaseResult(model: model, profile: profile.name, caseID: replayCase.id, surface: replayCase.surface,
                                  tags: replayCase.tags ?? [], characters: replayCase.text.count, keys: 0, acceptKeys: 0,
                                  acceptedChars: 0, requests: 0, shown: 0, helped: 0, firstMs: nil, requestMs: [],
                                  aiShown: 0)
    result.seed = seed
    var events: [ReplayEvent] = []
    var pinnedStyle: [String] = []
    await engine.prewarm(replayRequest(replayCase, profile: profile, before: typist.before, style: [], decode: decode,
                                       id: counter.next()))
    var lastRequested = -1
    // The gap before the next key, once drawn (a request's fate depends on it).
    var nextGap: Double?
    func lastChar(_ t: Typist) -> Character? { t.before.last }

    // Shows `text` and decides once whether to take from it.
    // Words 1-3 of a line (`EarlyLineFloor`): which early word each shown suggestion came at (0 = later).
    var eventWords: [Int] = []
    func earlyWord(_ before: String) -> Int {
        let w = TypedWords.onCurrentLine(before, surface: replayCase.surface)
        return (1...3).contains(w) ? w : 0
    }
    func typeNextCounted() {
        typist.typeNext()
        let w = earlyWord(typist.before)
        if w > 0 { result.earlyTyped[w - 1] += 1 }
    }

    func show(_ text: String, before: String, scores: ConfidenceRecord?) {
        typist.show(text)
        let w = earlyWord(before)
        eventWords.append(w)
        if w > 0 { result.earlyShown[w - 1] += 1 }
        let ai = classifier.isAIVoice(before: before, completion: text)
        if ai { result.aiShown += 1 }
        events.append(ReplayEvent(model: model, profile: profile.name, caseID: replayCase.id,
                                  before: String(before.suffix(80)), suggestion: text,
                                  next: String(typist.remaining.prefix(text.count + 12)), units: 0, chars: 0,
                                  aiVoice: ai, confidence: scores))
        let run = rightRun(text, next: typist.remaining, options: typist.options)
        guard clock.uniform() < fit.acceptProbability(units: run.units, chars: run.chars) else { return }
        var limit = 1
        while limit < run.units, clock.uniform() < fit.continueProb { limit += 1 }
        _ = typist.acceptMatching(limit: limit)
        nextGap = nil   // a take resets the rhythm: the next gap is drawn fresh
    }

    while !typist.done {
        if typist.ghost == nil, typist.position != lastRequested,
           TypedWords.onCurrentLine(typist.before, surface: replayCase.surface) >= HunchSettings.requiredWords(start: minWords) {
            lastRequested = typist.position
            let gap = nextGap ?? clock.gap(after: lastChar(typist))
            nextGap = gap
            if gap < Double(pauseMs) {
                result.cancelled += 1   // the next key came within the pause: never reached the model
            } else {
                if pinnedStyle.isEmpty, profile.persona == nil {
                    pinnedStyle = styleFor(profile: profile, before: typist.before, pool: pool)
                }
                var request = replayRequest(replayCase, profile: profile, before: typist.before, style: pinnedStyle,
                                            decode: decode, id: counter.next())
                if let phrases { request.bias = phrases.bias(for: replayCase, before: typist.before) }
                if let path = profile.persona, let persona = Persona.cached(path) {
                    await persona.personalize(&request, case: replayCase, before: typist.before)
                }
                await applyLearned(&request, profile: profile, case: replayCase, before: typist.before)
                _ = recorder.take()
                let start = ContinuousClock.now
                let outcome = try? await engine.complete(request, partial: { _ in })
                let ms = milliseconds(ContinuousClock.now - start)
                let scores = recorder.take().map(ConfidenceRecord.init)
                result.requests += 1
                result.requestMs.append(ms)
                if result.firstMs == nil { result.firstMs = ms }
                if let outcome, case .show(let text) = outcome.outcome, text.contains(where: { !$0.isWhitespace }) {
                    let arrive = Double(pauseMs) + ms
                    if arrive <= gap {
                        show(text, before: typist.before, scores: scores)
                    } else {
                        // Late: the keys typed while it was coming must be its first characters.
                        let before = typist.before
                        // The first key lands at `gap`; keep typing until the result arrives before a key.
                        var elapsed = gap
                        var typedMeanwhile = ""
                        nextGap = nil
                        while !typist.done {
                            let c = typist.remaining.first!
                            typeNextCounted()
                            typedMeanwhile.append(c)
                            let g = clock.gap(after: c)
                            if elapsed + g > arrive { nextGap = elapsed + g - arrive; break }
                            elapsed += g
                        }
                        if text.hasPrefix(typedMeanwhile), text.count > typedMeanwhile.count, !typist.done {
                            show(String(text.dropFirst(typedMeanwhile.count)), before: before + typedMeanwhile, scores: scores)
                        } else {
                            result.late += 1
                        }
                        continue
                    }
                }
            }
        }
        if typist.done { break }
        typeNextCounted()
        nextGap = nil
    }
    for index in events.indices where index < typist.eventUnits.count {
        events[index].units = typist.eventUnits[index]
        events[index].chars = typist.eventChars[index]
        if events[index].units > 0, eventWords[index] > 0 { result.earlyHelped[eventWords[index] - 1] += 1 }
    }
    result.acceptedByKey = acceptedByKeptKey(events)
    result.keys = typist.keys
    result.acceptKeys = typist.acceptKeys
    result.acceptedChars = typist.acceptedChars
    result.shown = events.count
    result.helped = events.filter { $0.units > 0 }.count
    return (result, events)
}

/// Per case and run, for the suite's statistics (`case-results.jsonl`).
func replayCaseJSONL(_ runs: [ReplayModelRun], cases: [ReplayCase]) -> String {
    struct Row: Encodable {
        var model: String, profile: String, seed: UInt64, id: String, surface: String, tags: [String]
        var characters: Int, keys: Int, acceptKeys: Int, acceptedChars: Int, requests: Int, shown: Int, helped: Int
        var late: Int, cancelled: Int, aiShown: Int
        var earlyTyped: [Int], earlyShown: [Int], earlyHelped: [Int]
        var acceptedByKey: [String: Int]
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return runs.flatMap { run in
        run.results.map { r in
            let row = Row(model: run.model, profile: r.profile, seed: r.seed, id: r.caseID, surface: r.surface.rawValue,
                          tags: r.tags, characters: r.characters, keys: r.keys, acceptKeys: r.acceptKeys,
                          acceptedChars: r.acceptedChars, requests: r.requests, shown: r.shown, helped: r.helped,
                          late: r.late, cancelled: r.cancelled, aiShown: r.aiShown,
                          earlyTyped: r.earlyTyped, earlyShown: r.earlyShown, earlyHelped: r.earlyHelped,
                          acceptedByKey: r.acceptedByKey)
            return String(decoding: (try? encoder.encode(row)) ?? Data(), as: UTF8.self) + "\n"
        }
    }.joined()
}
