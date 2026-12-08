// `sim-live`: does replay predict what really happened? The typing samples are the messages the
// user really typed while the live log recorded what their suggestions did. Each sample becomes a
// replay case (its final text, app, and the screen from a matching eval capture); the live rows in
// the sample's time window are its real outcome. Both config periods of the log are replayed with
// that period's settings (pause etc.), with the perfect and the realistic typist, and compared per
// message. If they disagree, the live numbers are the truth and the simulator is what's wrong.
import Foundation
import HunchCore

struct SimLiveCase: Codable {
    var id: String
    var period: Int
    var app: String
    var site: String?
    var shown: Int
    var taken: Int
    var acceptedChars: Int
    var charKeys: Int
    var characters: Int
}

/// App display name (typing samples) to the bundle id the live log uses.
func simLiveBundleMatch(app: String, bundle: String) -> Bool {
    let known = ["Messages": "com.apple.MobileSMS", "ChatGPT": "com.openai.chat", "Google Chrome": "com.google.Chrome",
                 "Codex": "com.openai.codex"]
    if let id = known[app] { return bundle == id }
    return bundle.lowercased().contains(app.lowercased().replacingOccurrences(of: " ", with: ""))
}

func simLiveSurface(app: String, site: String?) -> SurfaceKind {
    let a = app.lowercased(), s = (site ?? "").lowercased()
    if a.contains("claude") || a.contains("chatgpt") || s.contains("claude.ai") || s.contains("chatgpt") { return .agentPrompt }
    if ["messages", "discord", "whatsapp", "slack", "line", "telegram", "signal"].contains(where: a.contains)
        || s.contains("discord") || s.contains("reddit") || s.contains("youtube") { return .chat }
    if a.contains("mail") || a.contains("outlook") || s.contains("mail.google") { return .email }
    if a.contains("textedit") || a.contains("notes") || a.contains("pages") { return .document }
    if s.contains("google.") || s.contains("amazon.") { return .search }
    return .unknown
}

private func isoDate(_ s: String) -> Date? { ISO8601DateFormatter().date(from: s) }

func runSimLiveCommand(_ args: [String]) async -> Int32 {
    let parsed = ParsedArgs(args, valueOptions: ["--model", "--settings", "--boundary", "--out", "--fit", "--seeds", "--limit"])
    let logs = NSHomeDirectory() + "/Library/Logs/Hunch/"
    let settingsPath = parsed.value("--settings") ?? NSHomeDirectory() + "/Library/Application Support/Hunch/settings.json"
    let boundary = parsed.value("--boundary") ?? "2026-11-26T15:42:00Z"
    let out = parsed.value("--out") ?? "eval/local/real-world/sim-live"
    let fitPath = parsed.value("--fit") ?? "eval/local/real-world/typist-fit-p1.json"
    let seeds = parsed.value("--seeds") ?? "1,2"
    guard let model = parsed.value("--model") else {
        printErr("usage: hunch-eval sim-live --model <gguf> [--settings settings.json] [--boundary ISO] [--fit typist-fit.json] "
            + "[--seeds 1,2] [--limit N] [--out dir] [--report-only]")
        return ExitCode.usage
    }
    do {
        try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
        let samples = readTypingSamples(logs + "typing-samples.jsonl")
        let live = try readLiveLog(logs + "live-outcomes.jsonl")
        let captures = (try? loadReplayCases(logs + "eval-captures.jsonl")) ?? []
        var cases: [[ReplayCase]] = [[], []]
        var truth: [SimLiveCase] = []
        var matchedRows = Set<Int>()
        for sample in samples {
            guard let end = isoDate(sample.capturedAt), let first = sample.keys.first, let last = sample.keys.last,
                  sample.final.count >= 12 else { continue }
            let start = end.addingTimeInterval(-(last.d - first.d) / 1000 - 3)
            let rows = live.suggestions.indices.filter { i in
                let r = live.suggestions[i]
                guard let at = isoDate(r.at) else { return false }
                return at >= start && at <= end.addingTimeInterval(2) && simLiveBundleMatch(app: sample.app, bundle: r.app)
            }
            rows.forEach { matchedRows.insert($0) }
            let period = sample.capturedAt < boundary ? 1 : 2
            let sites = Dictionary(grouping: rows.compactMap { live.suggestions[$0].site }, by: { $0 })
            let site = sites.max { $0.value.count < $1.value.count }?.key
            let id = "ts-" + sample.capturedAt.replacingOccurrences(of: ":", with: "")
            let text = sample.final
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            // The screen the model saw, from the eval capture of the same message.
            let capture = captures.first { c in
                guard let at = c.capturedAt.flatMap(isoDate), abs(at.timeIntervalSince(end)) < 900 else { return false }
                let t = c.text.trimmingCharacters(in: .whitespacesAndNewlines)
                return t.count >= 10 && (t.contains(trimmed) || trimmed.contains(t))
            }
            let replayCase = ReplayCase(id: id, surface: simLiveSurface(app: sample.app, site: site), tags: ["sim-live", "p\(period)"],
                                        app: sample.app, domain: capture?.domain ?? site, windowTitle: capture?.windowTitle,
                                        fieldLabel: nil, screen: capture?.screen, clipboard: nil, prefix: nil, text: text,
                                        capturedAt: sample.capturedAt)
            cases[period - 1].append(replayCase)
            let charKeys = sample.keys.filter { $0.c != "\t" && $0.c != "\u{8}" }.count
            truth.append(SimLiveCase(id: id, period: period, app: sample.app, site: site, shown: rows.count,
                                     taken: rows.filter { live.suggestions[$0].accepts > 0 }.count,
                                     acceptedChars: rows.reduce(0) { $0 + live.suggestions[$1].acceptedChars },
                                     charKeys: charKeys, characters: text.count))
        }
        if let limit = parsed.value("--limit").flatMap(Int.init) {
            cases = cases.map { Array($0.prefix(limit)) }
            let keep = Set(cases.flatMap { $0.map(\.id) })
            truth = truth.filter { keep.contains($0.id) }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        for (i, list) in cases.enumerated() {
            try list.map { String(decoding: try encoder.encode($0), as: UTF8.self) }.joined(separator: "\n")
                .write(toFile: "\(out)/cases-p\(i + 1).jsonl", atomically: true, encoding: .utf8)
        }
        try truth.map { String(decoding: try encoder.encode($0), as: UTF8.self) }.joined(separator: "\n")
            .write(toFile: "\(out)/live.jsonl", atomically: true, encoding: .utf8)
        printErr("sim-live: \(cases[0].count) + \(cases[1].count) messages; \(matchedRows.count) of \(live.suggestions.count) live suggestions fall inside them; "
            + "\(cases.flatMap { $0 }.filter { $0.screen != nil }.count) have a captured screen")

        // Settings per period: the current settings with each period's pause; print the config ids.
        let base = try loadSettings(settingsPath)
        for pause in [0, 500] {
            var s = base
            s.suggestionPauseMs = pause
            try encoder.encode(s).write(to: URL(fileURLWithPath: "\(out)/settings-pause\(pause).json"))
            printErr("pause \(pause) ms: config id \(liveConfigID(s))")
        }
        let profile = ReplayProfile(name: "live", screen: true, windowTitle: base.windowTitleContextEnabled, clipboard: false,
                                    about: base.usePersonalInfo && !base.aboutMe.isEmpty ? base.aboutMe : nil,
                                    styleExamples: base.learning.styleExamplesEnabled ? 2 : 0, languages: ["en", "zh-Hant"],
                                    preferredHan: "traditional", screenTokenLimit: base.screenContextTokenLimit, persona: nil)
        try encoder.encode(profile).write(to: URL(fileURLWithPath: "\(out)/profile-live.json"))

        // Runs: each period at its own pause with both typists, and the realistic typist at the
        // other period's pause (what replay predicts the pause change does to the same messages).
        let runs: [(name: String, period: Int, pause: Int, typist: String)] = [
            ("p1-perfect", 1, 0, "perfect"), ("p1-real", 1, 0, "real=" + fitPath), ("p1-real-pause500", 1, 500, "real=" + fitPath),
            ("p2-perfect", 2, 500, "perfect"), ("p2-real", 2, 500, "real=" + fitPath), ("p2-real-pause0", 2, 0, "real=" + fitPath),
        ]
        if !parsed.flags.contains("--report-only") {
            for run in runs where !FileManager.default.fileExists(atPath: "\(out)/\(run.name)/case-results.jsonl") {
                printErr("sim-live: run \(run.name)")
                let code = await runReplayCommand(["--models", model, "--cases", "\(out)/cases-p\(run.period).jsonl",
                                                   "--profiles", "\(out)/profile-live.json",
                                                   "--settings", "\(out)/settings-pause\(run.pause).json",
                                                   "--typist", run.typist, "--typist-seeds", seeds, "--probes", "0",
                                                   "--out", "\(out)/\(run.name)"])
                guard code == ExitCode.ok else { throw EvalError("replay \(run.name) failed") }
            }
        }
        let report = try simLiveReport(out: out, truth: truth, runs: runs.map { ($0.name, $0.period, $0.pause) },
                                       fit: try TypistFit.load(fitPath), fitPath: fitPath)
        try report.write(toFile: "\(out)/sim-live-report.md", atomically: true, encoding: .utf8)
        printOut(report)
        return ExitCode.ok
    } catch {
        printErr("sim-live: \(error)")
        return ExitCode.failure
    }
}

struct CaseResultRow: Decodable {
    var model: String, profile: String, seed: UInt64, id: String, surface: String, tags: [String]
    var characters: Int, keys: Int, acceptKeys: Int, acceptedChars: Int, requests: Int, shown: Int, helped: Int
    var late: Int, cancelled: Int, aiShown: Int
    /// Words 1, 2, 3 of a line (realistic typist; nil in runs from before 2026-11-30).
    var earlyTyped: [Int]?, earlyShown: [Int]?, earlyHelped: [Int]?
    /// Accepted characters per kept-calibration cell (nil in runs from before 2026-12-06).
    var acceptedByKey: [String: Int]?
    var typed: Int { characters - acceptedChars }
}

func readCaseResults(_ path: String) throws -> [CaseResultRow] {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { throw EvalError("cannot read \(path)") }
    return try text.split(separator: "\n").map { try JSONDecoder().decode(CaseResultRow.self, from: Data($0.utf8)) }
}

private func simLiveReport(out: String, truth: [SimLiveCase], runs: [(String, Int, Int)], fit: TypistFit,
                           fitPath: String) throws -> String {
    var md = "# Sim-to-live check\n\nMessages: the typing samples; truth: the live log's rows inside each message's time window. "
        + "Period 1 = config `38661502` (pause 0), period 2 = `e017d0f4` (pause 500 ms). Realistic typist fit: `\(fitPath)` "
        + "(\(fit.source)). Numbers are ratios of sums over messages, 95 % bootstrap intervals over messages; realistic runs average their seeds.\n\n"
    let metrics: [(name: String, scale: Double, live: (SimLiveCase) -> RatioParts, sim: (CaseResultRow) -> RatioParts)] = [
        ("shown per 100 typed keys", 100, { RatioParts(num: Double($0.shown), den: Double($0.charKeys)) },
         { RatioParts(num: Double($0.shown), den: Double($0.typed)) }),
        ("taken per shown", 1, { RatioParts(num: Double($0.taken), den: Double($0.shown)) },
         { RatioParts(num: Double($0.helped), den: Double($0.shown)) }),
        ("characters accepted per 100 typed", 100, { RatioParts(num: Double($0.acceptedChars), den: Double($0.charKeys)) },
         { RatioParts(num: Double($0.acceptedChars), den: Double($0.typed)) }),
    ]
    for period in [1, 2] {
        let mine = truth.filter { $0.period == period }
        md += "## Period \(period) (\(mine.count) messages)\n\n| metric | live | " + runs.filter { $0.1 == period }.map { "\($0.0) (pause \($0.2))" }.joined(separator: " | ")
            + " | realistic − live (paired) |\n|---|---|" + String(repeating: "---|", count: runs.filter { $0.1 == period }.count) + "---|\n"
        for metric in metrics {
            let liveParts = Dictionary(uniqueKeysWithValues: mine.map { ($0.id, metric.live($0)) })
            var row = "| \(metric.name) | \(Bootstrap.interval(Array(liveParts.values)).plain(metric.scale)) |"
            var gap = "–"
            for run in runs where run.1 == period {
                let path = "\(out)/\(run.0)/case-results.jsonl"
                guard let results = try? readCaseResults(path) else { row += " – |"; continue }
                let parts = Bootstrap.byCase(results.map { ($0.id, metric.sim($0)) })
                row += " \(Bootstrap.interval(Array(parts.values)).plain(metric.scale)) |"
                if run.0 == "p\(period)-real" {
                    gap = Bootstrap.paired(baseline: liveParts, candidate: parts).format(metric.scale)
                }
            }
            md += row + " \(gap) |\n"
        }
        md += "\n"
    }
    md += "Shown per typed key in the simulation counts the typist's typed characters; live counts character keys "
        + "(typos and their backspaced letters included), so live has a slightly larger denominator.\n"
    return md
}
