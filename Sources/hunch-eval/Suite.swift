// `suite`: the real-world eval for a config pair, baseline against candidate, in one command.
//
//   hunch-eval suite --baseline a.json --candidate b.json --decision d.json [--split dev] [--out dir]
//   hunch-eval suite --report <dir>          (re-read a finished run, e.g. after the judges)
//
// Cases: the current set (eval/local/real-world/current), rebuilt from the newest typing samples and
// captures whenever they changed; --historical uses the frozen set, --cases-dir any other.
// Tiers: replay of the real-world case set with the realistic typist (two seeds per config),
// suggested replies at an empty field (`replies-check`), and judges as typists across confidence
// bands (sets written here; the judges are Opus agents started by hand, then `--report`). Every row
// is candidate − baseline with a paired bootstrap 95 % interval over cases. The decision file holds
// the thresholds and must exist before the run; its hash is stamped into the report.
import CryptoKit
import HunchCore
import Foundation

struct SuiteConfig: Codable {
    var name: String
    /// A model file; "$M/" at the start means the models folder ($HUNCH_MODELS, else the usual one).
    var model: String
    /// Replay profile. Default: built from your saved settings, as the app sends context (screen,
    /// window title, About me, writing samples, screen budget) plus a realistic clipboard mix.
    var profile: String?
    /// Context to turn off in the default profile, for ablations: "screen", "windowTitle", "clipboard",
    /// "about", "styleExamples", "learned" (learned words, phrases and notes as of each case), "styleEchoes" (writing
    /// samples with any accepted suggestion text; needs learned on).
    var contextOff: [String]?
    /// Learned words, phrases and vocabulary notes from your real history as of each case's time, as
    /// the app sends them (`LearnedAsOf`, read only). On by default (when Personalize is on in the
    /// settings); `false` or `contextOff: ["learned"]` turns it off. Suite numbers from before
    /// 2026-11-28 ran without it and don't compare with later ones.
    var learnedAsOf: Bool?
    /// Extra `replay` options, as on the command line (e.g. ["--floor", "-3.0"]).
    var args: [String]?
    /// Realistic typist seeds (default "1,2"); an A/A check gives the candidate other seeds.
    var seeds: String?
    /// Extra `replies-check` options; `"replies": false` skips the tier.
    var replies: Bool?
    var repliesArgs: [String]?
    /// The `hunch-eval` this arm runs with (default: this one). For a version bake-off, each version's
    /// own build (built in its own worktree), so it brings that version's engine, framers and screen
    /// pipeline. It must know the suite's `replay` options (`--typist real`, `--settings`, `--points`).
    var evalBinary: String?
}

struct SuiteRule: Codable {
    /// A metric name from the verdict table (`netTime`, `acceptedPer100`, `repliesUsable`, `judgeCloseness`, …).
    var metric: String
    /// "better": the interval's low end must be above `margin`; "noWorse": above −`margin`.
    /// For lower-is-better rows (shown with no word taken, shown at a finished message): "fewer": the
    /// high end must be below −`margin`; "noMore": below `margin`.
    var kind: String
    var margin: Double
}

struct SuiteDecision: Codable {
    var written: String
    var question: String
    var split: String
    /// The first rule is the primary one.
    var rules: [SuiteRule]
    var note: String?
}

func expandModel(_ path: String) -> String {
    guard path.hasPrefix("$M/") else { return path }
    let root = ProcessInfo.processInfo.environment["HUNCH_MODELS"] ?? "/Volumes/Samsung 1TB/LLM/GhostType"
    return root + "/" + path.dropFirst(3)
}

func runSelf(_ args: [String], log: String, binary: String? = nil) throws -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: binary ?? CommandLine.arguments[0])
    process.arguments = args
    FileManager.default.createFile(atPath: log, contents: nil)
    let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: log))
    process.standardOutput = handle
    process.standardError = handle
    try process.run()
    process.waitUntilExit()
    try handle.close()
    return process.terminationStatus
}

private func decodeFile<T: Decodable>(_ type: T.Type, _ path: String) throws -> T {
    guard let data = FileManager.default.contents(atPath: path) else { throw EvalError("cannot read \(path)") }
    return try JSONDecoder().decode(T.self, from: data)
}

func runSuiteCommand(_ args: [String]) async -> Int32 {
    let parsed = ParsedArgs(args, valueOptions: ["--baseline", "--candidate", "--decision", "--split", "--out", "--report",
                                                 "--cases-dir", "--fit", "--per-band", "--finished", "--early", "--judges", "--probes", "--settings"])
    if let dir = parsed.value("--report") {
        do {
            let report = try suiteReport(dir: dir)
            printOut(report)
            return ExitCode.ok
        } catch {
            printErr("suite: \(error)")
            return ExitCode.failure
        }
    }
    guard let basePath = parsed.value("--baseline"), let candPath = parsed.value("--candidate"),
          let decisionPath = parsed.value("--decision") else {
        printErr("usage: hunch-eval suite --baseline a.json --candidate b.json --decision d.json [--split dev|test] "
            + "[--out dir] [--cases-dir dir | --historical] [--fit typist-fit.json] [--probes 160] [--probes-only] [--per-band 10] [--finished 6] [--early 0] [--judges 3] [--settings settings.json] [--differ-only]\n"
            + "       hunch-eval suite --report <dir>")
        return ExitCode.usage
    }
    let split = parsed.value("--split") ?? "dev"
    guard let casesDir = await resolveCasesDir(parsed, command: "suite") else { return ExitCode.failure }
    let fit = parsed.value("--fit") ?? "eval/local/real-world/typist-fit.json"
    do {
        let baseline = try decodeFile(SuiteConfig.self, basePath)
        let candidate = try decodeFile(SuiteConfig.self, candPath)
        let decisionData = FileManager.default.contents(atPath: decisionPath) ?? Data()
        let decision = try JSONDecoder().decode(SuiteDecision.self, from: decisionData)
        guard decision.split == split else {
            throw EvalError("the decision file is for split \(decision.split), not \(split); write the thresholds for this split first")
        }
        guard !decision.rules.isEmpty else { throw EvalError("the decision file needs at least one rule") }
        let cases = "\(casesDir)/cases-\(split).jsonl"
        guard FileManager.default.fileExists(atPath: cases) else { throw EvalError("no case set \(cases) (run real-cases)") }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
        let out = parsed.value("--out") ?? "eval/local/real-world/suite/\(baseline.name)-vs-\(candidate.name)-\(split)-\(stamp)"
        try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
        // Freeze what this run was judged by, before anything runs.
        try decisionData.write(to: URL(fileURLWithPath: out + "/decision.json"))
        let meta: [String: String] = [
            "decisionSHA256": SHA256.hash(data: decisionData).map { String(format: "%02x", $0) }.joined(),
            "decisionFile": decisionPath, "started": ISO8601DateFormatter().string(from: Date()), "split": split,
            "cases": cases, "fit": fit,
            "casesSHA256": SHA256.hash(data: FileManager.default.contents(atPath: cases) ?? Data()).map { String(format: "%02x", $0) }.joined(),
        ]
        try JSONEncoder().encode(meta).write(to: URL(fileURLWithPath: out + "/meta.json"))
        try JSONEncoder().encode(["baseline": baseline, "candidate": candidate]).write(to: URL(fileURLWithPath: out + "/configs.json"))

        // The user's settings (decode, length, pause, context switches), frozen into the run.
        let settingsPath = out + "/settings.json"
        if !FileManager.default.fileExists(atPath: settingsPath) {
            let source = parsed.value("--settings") ?? NSHomeDirectory() + "/Library/Application Support/Hunch/settings.json"
            guard let data = FileManager.default.contents(atPath: source) else { throw EvalError("cannot read settings \(source)") }
            try data.write(to: URL(fileURLWithPath: settingsPath))
        }
        let settings = try loadSettings(settingsPath)
        let probes = parsed.value("--probes") ?? "160"
        // `--early N`: N judged moments at words 1-3 of a line (Auto's early-line bars), from 3N early probes.
        let early = parsed.value("--early").flatMap(Int.init) ?? 0
        func profilePath(_ arm: String, _ config: SuiteConfig) throws -> String {
            if let p = config.profile { return p }
            let off = Set(config.contextOff ?? [])
            var profile = suiteLiveProfile(settings, off: off)
            if config.learnedAsOf == false { profile.learnedAsOf = nil }
            else if profile.learnedAsOf == true { profile.name += "-learned" }
            let path = "\(out)/profile-\(arm).json"
            try JSONEncoder().encode(profile).write(to: URL(fileURLWithPath: path))
            return path
        }
        func replayArgs(_ arm: String, _ config: SuiteConfig) throws -> [String] {
            ["replay", "--models", expandModel(config.model), "--cases", cases, "--profiles", try profilePath(arm, config),
             "--settings", settingsPath, "--app-screen-tag", "src:repo"] + (config.args ?? [])
        }
        for (arm, config) in [("baseline", baseline), ("candidate", candidate)] {
            let dir = "\(out)/\(arm)"
            // `--probes-only`: no realistic-typist replay (no typing rows), only the probes the judged moments come from.
            let probesOnly = parsed.flags.contains("--probes-only")
            if !FileManager.default.fileExists(atPath: dir + (probesOnly ? "/confidence.jsonl" : "/case-results.jsonl")) {
                printErr("suite: \(probesOnly ? "probes" : "replay") \(arm) (\(config.name))")
                let typing = probesOnly ? ["--probes-only"]
                    : ["--typist", "real=" + fit, "--typist-seeds", config.seeds ?? "1,2"]
                let args = try replayArgs(arm, config) + typing + ["--probes", probes, "--seed", "4", "--out", dir]
                    + (early > 0 ? ["--early-probes", String(early * 3)] : [])
                guard try runSelf(args, log: "\(out)/\(arm)-replay.log", binary: config.evalBinary) == 0 else { throw EvalError("replay \(arm) failed; see \(out)/\(arm)-replay.log") }
            }
            if config.replies ?? true, !FileManager.default.fileExists(atPath: "\(out)/replies-\(arm)/replies-results.jsonl") {
                printErr("suite: replies \(arm)")
                var moments = ["eval/replies/tier-moments.jsonl"]
                if FileManager.default.fileExists(atPath: "\(casesDir)/replies-moments-private.jsonl") {
                    moments.append("\(casesDir)/replies-moments-private.jsonl")
                }
                let args = ["replies-check", "--model", expandModel(config.model), "--moments"] + moments
                    + ["--runs", "2", "--out", "\(out)/replies-\(arm)"] + (config.repliesArgs ?? [])
                guard try runSelf(args, log: "\(out)/replies-\(arm).log", binary: config.evalBinary) == 0 else { throw EvalError("replies \(arm) failed; see \(out)/replies-\(arm).log") }
            }
        }
        // Judged acceptance across confidence bands (the judges themselves run outside this command):
        // pick the moments, ask both arms again after one and two more letters, write the sets.
        let caseList = try loadReplayCases(cases)
        let writer = caseList.filter { ($0.tags ?? []).contains("src:typing") || ($0.tags ?? []).contains("src:history") }
            .map(\.text).prefix(12)
        let judging = "\(out)/judging"
        var counts: [String: Int] = [:]
        if !FileManager.default.fileExists(atPath: judging + "/moments.json") {
            counts = try selectBandMoments(baseline: "\(out)/baseline/confidence.jsonl", candidate: "\(out)/candidate/confidence.jsonl",
                                           cases: caseList, out: judging, perBand: parsed.value("--per-band").flatMap(Int.init) ?? 10,
                                           finished: parsed.value("--finished").flatMap(Int.init) ?? 6, early: early,
                                           differOnly: parsed.flags.contains("--differ-only"))
        }
        for (arm, config) in [("baseline", baseline), ("candidate", candidate)] {
            let dir = "\(out)/\(arm)-steer"
            if !FileManager.default.fileExists(atPath: dir + "/confidence.jsonl") {
                printErr("suite: steering suggestions \(arm)")
                let args = try replayArgs(arm, config) + ["--points", judging + "/steer-points.json", "--out", dir]
                guard try runSelf(args, log: "\(out)/\(arm)-steer.log", binary: config.evalBinary) == 0 else { throw EvalError("steering \(arm) failed; see \(out)/\(arm)-steer.log") }
            }
        }
        try writeBandJudgeSets(dir: judging, baselineSteer: "\(out)/baseline-steer/confidence.jsonl",
                               candidateSteer: "\(out)/candidate-steer/confidence.jsonl", cases: caseList,
                               judges: parsed.value("--judges").flatMap(Int.init) ?? 3,
                               about: settings.usePersonalInfo ? settings.aboutMe : "", writerSamples: Array(writer))
        printErr("suite: judge sets in \(judging) (moments per band: \(counts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))). "
            + "Start one Opus agent per set with eval/judging/acceptance-prompt.md, STEP 1 then STEP 2 ({DIR} = \(judging)), "
            + "then: hunch-eval suite --report \(out)")
        let report = try suiteReport(dir: out)
        printOut(report)
        return ExitCode.ok
    } catch {
        printErr("suite: \(error)")
        return ExitCode.failure
    }
}

struct SuiteRow {
    var metric: String
    var label: String
    var scale: Double
    var digits: Int
    var baseline: Interval
    var candidate: Interval
    var diff: Interval
    var n: Int
}

/// Builds the verdict table from a finished run folder.
func suiteReport(dir: String) throws -> String {
    let decision = try decodeFile(SuiteDecision.self, dir + "/decision.json")
    let meta = (try? decodeFile([String: String].self, dir + "/meta.json")) ?? [:]
    let configs = (try? decodeFile([String: SuiteConfig].self, dir + "/configs.json")) ?? [:]
    let fit = try TypistFit.load(meta["fit"] ?? "eval/local/real-world/typist-fit.json")
    // A `--probes-only` run has no typing replay: its table is the judges' rows alone.
    let a = (try? readCaseResults(dir + "/baseline/case-results.jsonl")) ?? []
    let b = (try? readCaseResults(dir + "/candidate/case-results.jsonl")) ?? []
    var rows: [SuiteRow] = []
    func add(_ metric: String, _ label: String, scale: Double = 1, digits: Int = 2, _ part: (CaseResultRow) -> RatioParts,
             filter: (CaseResultRow) -> Bool = { _ in true }) {
        let pa = Bootstrap.byCase(a.filter(filter).map { ($0.id, part($0)) })
        let pb = Bootstrap.byCase(b.filter(filter).map { ($0.id, part($0)) })
        rows.append(SuiteRow(metric: metric, label: label, scale: scale, digits: digits,
                             baseline: Bootstrap.interval(Array(pa.values)), candidate: Bootstrap.interval(Array(pb.values)),
                             diff: Bootstrap.paired(baseline: pa, candidate: pb), n: Set(pa.keys).intersection(pb.keys).count))
    }
    let net: (CaseResultRow, Double) -> RatioParts = { r, cost in
        netTimeSavedParts(characters: r.characters, keys: r.keys, shown: r.shown, keyMs: fit.keyMs, readCostMs: cost)
    }
  if !a.isEmpty, !b.isEmpty {
    add("netTime", "net time saved, s per 100 chars (reading 150 ms)", { net($0, fit.readCostMs) })
    add("netTime0", "  … reading 0 ms", { net($0, 0) })
    add("netTime300", "  … reading 300 ms", { net($0, 300) })
    add("acceptedPer100", "characters accepted per 100 typed", scale: 100, { RatioParts(num: Double($0.acceptedChars), den: Double($0.typed)) })
    // Estimated kept: each accept times its live kept rate (confidence band × length), so a build that
    // wins accepts the writer then edits back doesn't look better than it is.
    if let calibration = KeptCalibration.load(meta["keptCalibration"] ?? KeptCalibration.defaultPath),
       a.allSatisfy({ $0.acceptedByKey != nil }), b.allSatisfy({ $0.acceptedByKey != nil }) {
        add("estKeptPer100", "est. characters kept per 100 typed (live kept rate, \(calibration.basis) watch)", scale: 100,
            { RatioParts(num: calibration.estimatedKept($0.acceptedByKey ?? [:]), den: Double($0.typed)) })
    }
    add("takenPerShown", "taken per shown", { RatioParts(num: Double($0.helped), den: Double($0.shown)) })
    add("shownPer100", "shown per 100 typed", scale: 100, { RatioParts(num: Double($0.shown), den: Double($0.typed)) })
    add("lateShare", "late (dropped) per request", { RatioParts(num: Double($0.late), den: Double($0.requests)) })
    add("keystrokesSaved", "keystrokes saved", scale: 100, digits: 1, { RatioParts(num: Double($0.characters - $0.keys), den: Double($0.characters)) })
    // Early in a line (words 1-3, where Auto raises its bars), and word 1 alone. Runs from before
    // 2026-11-30 have no early counts and skip these rows.
    if a.allSatisfy({ $0.earlyTyped != nil }), b.allSatisfy({ $0.earlyTyped != nil }), !a.isEmpty {
        func sum(_ v: [Int]?, _ words: [Int]) -> Double { Double(words.reduce(0) { $0 + (v?[$1 - 1] ?? 0) }) }
        for (tag, words, label) in [("early", [1, 2, 3], "words 1–3 of a line"), ("word1", [1], "word 1 of a line")] {
            add("shownPer100[\(tag)]", "  \(label): shown per 100 typed", scale: 100,
                { RatioParts(num: sum($0.earlyShown, words), den: sum($0.earlyTyped, words)) })
            add("takenPerShown[\(tag)]", "  \(label): taken per shown",
                { RatioParts(num: sum($0.earlyHelped, words), den: sum($0.earlyShown, words)) })
            add("shownUnusedPer100[\(tag)]", "  \(label): shown and not taken, per 100 typed (lower is better)", scale: 100,
                { RatioParts(num: sum($0.earlyShown, words) - sum($0.earlyHelped, words), den: sum($0.earlyTyped, words)) })
        }
    }
    // Your own messages with the screen the app really sent (captured), against those missing it.
    if let caseList = try? loadReplayCases(meta["cases"] ?? "") {
        let own = caseList.filter { ($0.tags ?? []).contains("src:typing") || ($0.tags ?? []).contains("src:history") }
        let withScreen = Set(own.filter { $0.screen != nil }.map(\.id)), without = Set(own.filter { $0.screen == nil }.map(\.id))
        add("netTime[own, captured screen]", "  net time saved, your messages with their captured screen", { net($0, fit.readCostMs) },
            filter: { withScreen.contains($0.id) })
        add("netTime[own, no screen captured]", "  net time saved, your messages without a captured screen", { net($0, fit.readCostMs) },
            filter: { without.contains($0.id) })
    }
    let buckets = Set(a.flatMap(\.tags).filter { $0.hasPrefix("bucket:") }).sorted()
    for bucket in buckets {
        add("netTime[\(bucket.dropFirst(7))]", "  net time saved, \(bucket.dropFirst(7))", { net($0, fit.readCostMs) },
            filter: { $0.tags.contains(bucket) })
    }
  }
    // Voice: the suggestions' style next to what the writer typed (`drift`). Rows compare the two
    // arms' suggestions; the writer's own value is in the label.
    if let csvA = try? String(contentsOfFile: dir + "/baseline/replay-suggestions.csv", encoding: .utf8),
       let csvB = try? String(contentsOfFile: dir + "/candidate/replay-suggestions.csv", encoding: .utf8) {
        let pa = Drift.sides(Drift.replayPairs(csv: csvA, surfaces: [:], by: "case"))
        let pb = Drift.sides(Drift.replayPairs(csv: csvB, surfaces: [:], by: "case"))
        for m in DriftMeasure.allCases {
            let writer = Bootstrap.interval(Array(pa.writer.values.map { m.parts($0) })).estimate * m.scale
            let a = pa.suggestion.mapValues { m.parts($0) }, b = pb.suggestion.mapValues { m.parts($0) }
            rows.append(SuiteRow(metric: "voice[\(m.rawValue)]", label: "voice: \(m.label) (writer \(String(format: "%.2f", writer)))",
                                 scale: m.scale, digits: 2, baseline: Bootstrap.interval(Array(a.values)),
                                 candidate: Bootstrap.interval(Array(b.values)), diff: Bootstrap.paired(baseline: a, candidate: b),
                                 n: Set(a.keys).intersection(b.keys).count))
        }
    }
    // Replies tier.
    if let ra = try? repliesPerMomentScores(dir + "/replies-baseline/replies-results.jsonl"),
       let rb = try? repliesPerMomentScores(dir + "/replies-candidate/replies-results.jsonl") {
        let pa = ra.mapValues { RatioParts(num: $0, den: 1) }, pb = rb.mapValues { RatioParts(num: $0, den: 1) }
        rows.append(SuiteRow(metric: "repliesUsable", label: "suggested replies: moments with a usable reply", scale: 1, digits: 2,
                             baseline: Bootstrap.interval(Array(pa.values)), candidate: Bootstrap.interval(Array(pb.values)),
                             diff: Bootstrap.paired(baseline: pa, candidate: pb), n: Set(pa.keys).intersection(pb.keys).count))
    }
    // Judges.
    let judging = try readBandJudging(dir + "/judging")
    if judging.judgesDone > 0 {
        var tables: [(String, String, [String: [String: RatioParts]])] = [
            ("judgeWords", "judges: words taken with Tab, as shown", judging.words),
            ("judgeUseful", "judges: share taking at least one word", judging.useful)]
        if judging.committedJudges > 0 {
            tables.append(("judgeCommitted", "judges: committed words taken, as shown (it knew what I meant)", judging.committed))
        }
        if judging.steerJudgesDone > 0 {
            tables.insert(("judgeSteerWords", "judges: words taken, best of as cut / +1 / +2 letters", judging.steerWords), at: 0)
        }
        tables.append(("judgeCloseness", "judges: closeness 1–5 (hidden texts too)", judging.closeness))
        tables.append(("judgeShownUnused", "judges: shown, no word taken (lower is better)", judging.shownUnused))
        if !(judging.finishedWords["baseline"] ?? [:]).isEmpty {
            tables.append(("judgeFinishedWords", "judges: words added to a finished message", judging.finishedWords))
        }
        let earlyIDs = Set(judging.bands.filter { $0.value == earlyBand }.keys)
        var word1IDs = Set<String>()
        if !earlyIDs.isEmpty, let data = FileManager.default.contents(atPath: dir + "/judging/moments.json"),
           let moments = try? JSONDecoder().decode([BandMoment].self, from: data) {
            let surfaces = Dictionary(((try? loadReplayCases(meta["cases"] ?? "")) ?? []).map { ($0.id, $0.surface) }) { x, _ in x }
            word1IDs = Set(moments.filter { m in
                earlyIDs.contains(String(m.moment))
                    && TypedWords.onCurrentLine(m.before, surface: surfaces[m.caseID] ?? .unknown) == 1
            }.map { String($0.moment) })
        }
        // Real screens (as the app sent them: eval captures and your typed messages) against hand-written ones.
        var sourceIDs: [(String, String, Set<String>)] = []
        if let data = FileManager.default.contents(atPath: dir + "/judging/moments.json"),
           let moments = try? JSONDecoder().decode([BandMoment].self, from: data) {
            let tags = Dictionary(((try? loadReplayCases(meta["cases"] ?? "")) ?? []).map { ($0.id, Set($0.tags ?? [])) }) { x, _ in x }
            let real = Set(moments.filter { !(tags[$0.caseID] ?? []).isDisjoint(with: ["src:capture", "src:typing"]) }.map { String($0.moment) })
            let all = Set(moments.map { String($0.moment) })
            if !real.isEmpty, real != all {
                sourceIDs = [("real", "  real screens (captures, your messages)", real),
                             ("handwritten", "  hand-written screens", all.subtracting(real))]
            }
        }
        for (metric, label, table) in tables {
            let pa = table["baseline"] ?? [:], pb = table["candidate"] ?? [:]
            rows.append(SuiteRow(metric: metric, label: label, scale: 1, digits: 2,
                                 baseline: Bootstrap.interval(Array(pa.values)), candidate: Bootstrap.interval(Array(pb.values)),
                                 diff: Bootstrap.paired(baseline: pa, candidate: pb), n: Set(pa.keys).intersection(pb.keys).count))
            // The early-line band (`--early`), and word 1 alone within it, for every judge table.
            if !earlyIDs.isEmpty {
                for (tag, ids, label) in [("early", earlyIDs, "early-line moments (words 1–3)"), ("word1", word1IDs, "  … word 1 only")] {
                    let fa = pa.filter { ids.contains($0.key) }, fb = pb.filter { ids.contains($0.key) }
                    rows.append(SuiteRow(metric: "\(metric)[\(tag)]", label: "  \(label)",
                                         scale: 1, digits: 2, baseline: Bootstrap.interval(Array(fa.values)),
                                         candidate: Bootstrap.interval(Array(fb.values)),
                                         diff: Bootstrap.paired(baseline: fa, candidate: fb), n: Set(fa.keys).intersection(fb.keys).count))
                }
            }
            for (tag, label, ids) in sourceIDs {
                let fa = pa.filter { ids.contains($0.key) }, fb = pb.filter { ids.contains($0.key) }
                rows.append(SuiteRow(metric: "\(metric)[\(tag)]", label: label, scale: 1, digits: 2,
                                     baseline: Bootstrap.interval(Array(fa.values)), candidate: Bootstrap.interval(Array(fb.values)),
                                     diff: Bootstrap.paired(baseline: fa, candidate: fb), n: Set(fa.keys).intersection(fb.keys).count))
            }
            if metric == tables[0].0 {
                for band in ConfidenceBand.allCases {
                    let ids = Set(judging.bands.filter { $0.value == band.rawValue }.keys)
                    let fa = pa.filter { ids.contains($0.key) }, fb = pb.filter { ids.contains($0.key) }
                    rows.append(SuiteRow(metric: "\(metric)[\(band.rawValue)]", label: "  baseline band \(band.rawValue)",
                                         scale: 1, digits: 2, baseline: Bootstrap.interval(Array(fa.values)),
                                         candidate: Bootstrap.interval(Array(fb.values)),
                                         diff: Bootstrap.paired(baseline: fa, candidate: fb), n: ids.count))
                }
            }
        }
    }

    // Finished messages: showing anything there costs a glance for nothing (no judges needed).
    if !(judging.finishedShown["baseline"] ?? [:]).isEmpty {
        let pa = judging.finishedShown["baseline"] ?? [:], pb = judging.finishedShown["candidate"] ?? [:]
        rows.append(SuiteRow(metric: "finishedShown", label: "shown at a finished message (lower is better)", scale: 1, digits: 2,
                             baseline: Bootstrap.interval(Array(pa.values)), candidate: Bootstrap.interval(Array(pb.values)),
                             diff: Bootstrap.paired(baseline: pa, candidate: pb), n: Set(pa.keys).intersection(pb.keys).count))
    }

    var md = "# Real-world suite: \(configs["baseline"]?.name ?? "baseline") vs \(configs["candidate"]?.name ?? "candidate")\n\n"
    md += "Split `\(meta["split"] ?? decision.split)`, cases `\(meta["cases"] ?? "")` (sha256 \(meta["casesSHA256"]?.prefix(12) ?? "")), "
        + "started \(meta["started"] ?? ""). Decision written \(decision.written), sha256 \(meta["decisionSHA256"]?.prefix(12) ?? ""): \(decision.question)\n\n"
    md += "Realistic typist (\(fit.source)); one key \(Int(fit.keyMs)) ms. Each row: ratio of sums over cases, 95 % paired bootstrap over cases "
        + "(2,000 resamples; seeds summed per case first).\n\n"
    // Learned words went on by default on 2026-11-28; say which arms had them so old and new runs aren't mixed up.
    let learned = ["baseline", "candidate"].map { arm -> String in
        let data = FileManager.default.contents(atPath: "\(dir)/profile-\(arm).json")
        let on = data.flatMap { try? JSONDecoder().decode(ReplayProfile.self, from: $0) }?.learnedAsOf == true
        return "\(arm) \(data == nil ? "custom profile" : on ? "on" : "off")"
    }
    md += "Learned words as of each case: \(learned.joined(separator: ", ")) (on by default since 2026-11-28; "
        + "earlier suite runs had them off and don't compare).\n\n"
    md += "| metric | n | baseline | candidate | candidate − baseline |\n|---|---|---|---|---|\n"
    for r in rows {
        md += "| \(r.label) | \(r.n) | \(r.baseline.plain(r.scale, digits: r.digits)) | \(r.candidate.plain(r.scale, digits: r.digits)) | \(r.diff.format(r.scale, digits: r.digits)) |\n"
    }
    if judging.judgesDone > 0 {
        md += String(format: "\nJudges: %d (%d with steering). Planted generic continuations taken (≥ 1 word): %.0f of %.0f. "
                     + "Same-start rule: %d of %d scores raised (a candidate with the same opening words got more of them).\n",
                     judging.judgesDone, judging.steerJudgesDone, judging.plantedAccepted.num, judging.plantedAccepted.den,
                     judging.prefixRaised, judging.scored)
        let examples = bandExamples(dir + "/judging", scores: judging)
        if !examples.isEmpty {
            try examples.write(toFile: dir + "/judging/examples.md", atomically: true, encoding: .utf8)
            md += "Example moments with the judges' reasons: `\(dir)/judging/examples.md`.\n"
        }
    } else {
        md += "\nJudges: not run yet (sets in `\(dir)/judging`).\n"
    }
    // Verdict against the rules written before the run.
    md += "\n## Verdict\n\n| rule | interval | pass |\n|---|---|---|\n"
    var allPass = true
    var primaryWorse = false
    var worse: [String] = []
    var missing = false
    for (i, rule) in decision.rules.enumerated() {
        guard let r = rows.first(where: { $0.metric == rule.metric }) else {
            md += "| \(rule.metric) \(rule.kind) \(rule.margin) | not measured | – |\n"
            missing = true
            allPass = false
            continue
        }
        let low = r.diff.low * r.scale
        let high = r.diff.high * r.scale
        let pass: Bool, losing: Bool
        switch rule.kind {
        case "better": pass = low > rule.margin; losing = high < 0
        case "fewer": pass = high < -rule.margin; losing = low > 0
        case "noMore": pass = high < rule.margin; losing = low > rule.margin
        default: pass = low > -rule.margin; losing = high < -rule.margin   // noWorse
        }
        if !pass { allPass = false }
        // A rule whose whole interval is on the losing side marks the candidate worse.
        if losing { worse.append(rule.metric); if i == 0 { primaryWorse = true } }
        md += "| \(rule.metric) \(rule.kind) (margin \(rule.margin)) | \(r.diff.format(r.scale, digits: r.digits)) | \(pass ? "yes" : "no") |\n"
    }
    let verdict = allPass ? "**ADOPT**: every rule passes."
        : primaryWorse ? "**WORSE**: the primary metric's whole interval is on the losing side."
        : !worse.isEmpty ? "**WORSE**: \(worse.joined(separator: ", ")) clearly worse (whole interval past the rule's margin)."
        : missing ? "**INCOMPLETE**: a rule's metric hasn't been measured yet (judges?)."
        : "**NO DIFFERENCE SHOWN**: within noise or a rule failed; keep the baseline."
    md += "\n\(verdict)\n"
    try md.write(toFile: dir + "/suite-report.md", atomically: true, encoding: .utf8)
    return md
}

/// The replay profile for the app as the user has it set up: the context the app sends, from settings.
func suiteLiveProfile(_ s: HunchSettings, off: Set<String>) -> ReplayProfile {
    ReplayProfile(name: off.isEmpty ? "live" : "live-no-" + off.sorted().joined(separator: "-"),
                  screen: !off.contains("screen"), windowTitle: s.windowTitleContextEnabled && !off.contains("windowTitle"),
                  clipboard: !off.contains("clipboard"),
                  // About me as the app sends it: the account's full name, then the About me text.
                  about: s.usePersonalInfo && !off.contains("about")
                      ? SuggestionRequestBuilder.aboutWriter(aboutMe: s.aboutMe, fullName: NSFullUserName(), loginName: NSUserName()) : nil,
                  styleExamples: s.learning.styleExamplesEnabled && !off.contains("styleExamples") ? 2 : 0,
                  languages: ["en", "zh-Hant"], preferredHan: "traditional", screenTokenLimit: s.screenContextTokenLimit,
                  persona: nil, clipboardFrom: off.contains("clipboard") ? nil : "eval/replay/persona.json",
                  learnedAsOf: s.learning.enabled && s.learning.strength > 0 && !off.contains("learned") ? true : nil,
                  learnedStrength: s.learning.strength,
                  styleEchoBelow: off.contains("styleEchoes") ? 0.001 : nil)
}
