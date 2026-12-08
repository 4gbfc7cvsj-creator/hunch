// Kept rate: how much accepted text is still there after the app's watch (30 s; 10 s in logs from
// before 2026-12-06). The live log gives the rate per first-word confidence band and suggestion
// length; replays only see what was accepted, so the suite multiplies each replay accept by its
// cell's live rate ("estimated kept"). Written by `hunch-eval live --calibration <file>`.
import Foundation

struct KeptCalibration: Codable {
    struct Cell: Codable {
        /// Accepted suggestions whose taken text was watched to the end (edited or not).
        var suggestions = 0
        var acceptedChars = 0
        var keptChars = 0
        var rate: Double? { acceptedChars == 0 ? nil : Double(keptChars) / Double(acceptedChars) }
    }

    var written: String
    var source: String
    /// "30 s" (the kept watch) or "10 s" (older lines, the regret watch), whichever had enough samples.
    var basis: String
    var minSamples: Int
    var overall: Cell
    var cells: [String: Cell]

    static let defaultPath = "eval/local/live-kept-calibration.json"

    /// The cell key: first-word confidence band (as in the live report) and suggestion length.
    static func key(firstLogProb: Float?, suggestion: String) -> String {
        "\(LiveStats.band(firstLogProb)) | \(lengthBucket(words: suggestion.split(whereSeparator: \.isWhitespace).count))"
    }

    static func lengthBucket(words: Int) -> String {
        switch words {
        case ...1: "1 word"
        case 2...3: "2–3 words"
        default: "4+ words"
        }
    }

    /// The live rate for a cell, falling back to the overall rate when the cell is thin.
    func rate(for key: String) -> Double {
        if let cell = cells[key], cell.suggestions >= minSamples, let r = cell.rate { return r }
        return overall.rate ?? 1
    }

    /// Characters expected to be kept from accepted characters by cell.
    func estimatedKept(_ acceptedByKey: [String: Int]) -> Double {
        acceptedByKey.reduce(0) { $0 + Double($1.value) * rate(for: $1.key) }
    }

    /// Builds the table from live suggestion lines. Lines with `watchedMs` were watched for 30 s;
    /// the rest (older builds) for 10 s. The 30 s lines are used once there are `minSamples` of them.
    static func build(lines: [LiveLine], source: String, minSamples: Int = 50, now: Date = Date()) -> KeptCalibration {
        var long: [String: Cell] = [:], short: [String: Cell] = [:]
        var longAll = Cell(), shortAll = Cell()
        for l in lines where l.kind == "suggestion" {
            guard let edited = l.editedAfterAccept, let chars = l.acceptedChars, chars > 0,
                  let text = l.suggestion else { continue }
            let k = key(firstLogProb: l.firstLogProb, suggestion: text)
            func add(_ c: inout Cell) {
                c.suggestions += 1
                c.acceptedChars += chars
                if !edited { c.keptChars += chars }
            }
            if l.watchedMs != nil {
                add(&long[k, default: Cell()]); add(&longAll)
            } else {
                add(&short[k, default: Cell()]); add(&shortAll)
            }
        }
        let useLong = longAll.suggestions >= minSamples
        let f = ISO8601DateFormatter()
        return KeptCalibration(written: f.string(from: now), source: source, basis: useLong ? "30 s" : "10 s",
                               minSamples: minSamples, overall: useLong ? longAll : shortAll,
                               cells: useLong ? long : short)
    }

    static func load(_ path: String) -> KeptCalibration? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return try? JSONDecoder().decode(KeptCalibration.self, from: data)
    }

    func markdown() -> String {
        var md = "| band | length | accepted | kept chars | rate used |\n|---|---|---|---|---|\n"
        let order = StatsBandOrder.labels
        func rank(_ k: String) -> (Int, String) {
            let parts = k.components(separatedBy: " | ")
            return (order.firstIndex(of: parts.first ?? "") ?? order.count, parts.last ?? "")
        }
        for k in cells.keys.sorted(by: { rank($0) < rank($1) }) {
            let c = cells[k]!
            let parts = k.components(separatedBy: " | ")
            let thin = c.suggestions < minSamples ? " (thin: overall used)" : ""
            md += "| \(parts.first ?? k) | \(parts.last ?? "") | \(c.suggestions) | "
                + "\(c.rate.map { String(format: "%.1f%%", 100 * $0) } ?? "–") | "
                + String(format: "%.1f%%", 100 * rate(for: k)) + thin + " |\n"
        }
        md += "| all | all | \(overall.suggestions) | \(overall.rate.map { String(format: "%.1f%%", 100 * $0) } ?? "–") | |\n"
        return md
    }
}

/// Accepted characters per calibration cell, from one case's replay events.
func acceptedByKeptKey(_ events: [ReplayEvent]) -> [String: Int] {
    var out: [String: Int] = [:]
    for e in events where e.chars > 0 {
        out[KeptCalibration.key(firstLogProb: e.confidence?.firstWord, suggestion: e.suggestion), default: 0] += e.chars
    }
    return out
}

extension KeptCalibration {
    static func selfTest(_ check: (Bool, String) -> Void) {
        func line(_ text: String, chars: Int, edited: Bool, watched: Double?, lp: Float = -0.2) -> LiveLine {
            LiveLine(kind: "suggestion", at: "2026-12-06T00:00:00Z", build: "b", config: "c", surface: "chat",
                     result: "acceptedFull", suggestion: text, acceptedChars: chars, editedAfterAccept: edited,
                     watchedMs: watched, firstLogProb: lp)
        }
        let old = (0..<4).map { line(" see you soon", chars: 12, edited: $0 == 0, watched: nil) }
        var cal = build(lines: old, source: "t", minSamples: 3)
        check(cal.basis == "10 s" && cal.overall.suggestions == 4, "kept: 10 s basis without new lines")
        check(abs(cal.rate(for: key(firstLogProb: -0.2, suggestion: " see you soon")) - 0.75) < 1e-9, "kept: cell rate")
        let new = (0..<3).map { _ in line(" ok", chars: 2, edited: false, watched: 30_000) }
        cal = build(lines: old + new, source: "t", minSamples: 3)
        check(cal.basis == "30 s" && cal.rate(for: "unknown | 4+ words") == 1, "kept: 30 s basis, thin cell falls back")
        check(abs(cal.estimatedKept(["x": 10]) - 10) < 1e-9, "kept: estimate")
        check(key(firstLogProb: nil, suggestion: " a b c d") == "unknown | 4+ words", "kept: key")
    }
}
