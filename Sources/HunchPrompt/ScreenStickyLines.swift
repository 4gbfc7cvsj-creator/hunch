import Foundation

/// Sticky screen lines (crunch job 26, on by default: `PromptCacheSwitches.screenStickyLines`). OCR
/// reads an unchanged line slightly differently from one capture to the next ("oid man" / "old man");
/// each such re-read changes the prompt from that line on and the cache rebuilds the rest. A new line
/// that is nearly the same as a line of the field's previous screen text, near the same place, keeps
/// the previous text instead. Real changes stay: a line that grew or shrank (text streaming in, a
/// line typed out), lines below the bar, and the last `keepLast` lines (the newest messages, nearest
/// the field) are never replaced.
public enum ScreenStickyLines {
    public static let longThreshold = 0.85
    public static let shortThreshold = 0.92
    /// Lines shorter than this need `shortThreshold`: one changed word is a bigger share of them.
    public static let shortLength = 20
    public static let keepLast = 2
    /// How far (in lines, after lining up the two reads) a match may be from the new line.
    static let reach = 4

    /// `new` with near-identical lines replaced by their text in `previous`. `keepsDigitEdits`: a line whose
    /// digits differ from the old one's is never replaced ("Ran 3 commands" → "Ran 6", "5:00" → "3:00",
    /// a date or price edited), at the cost of also re-reading OCR's digit slips and ticking counters.
    public static func apply(previous: [String], new: [String], keepsDigitEdits: Bool = false) -> [String] {
        guard !previous.isEmpty, !new.isEmpty else { return new }
        var firstIndex: [String: Int] = [:]
        for (i, line) in previous.enumerated() where firstIndex[line] == nil { firstIndex[line] = i }
        let offsets = new.enumerated().compactMap { i, line in firstIndex[line].map { $0 - i } }.sorted()
        let offset = offsets.isEmpty ? 0 : offsets[offsets.count / 2]
        var used = Set<Int>()
        var out = new
        for (i, line) in new.enumerated() {
            guard firstIndex[line] == nil, i < new.count - keepLast else { continue }
            let lo = max(0, i + offset - reach), hi = min(previous.count - 1, i + offset + reach)
            guard lo <= hi else { continue }
            let threshold = line.count >= shortLength ? longThreshold : shortThreshold
            var best = 0.0, bestIndex: Int?
            for j in lo...hi where !used.contains(j) {
                let old = previous[j]
                let longer = max(old.count, line.count)
                guard abs(old.count - line.count) <= longer * 3 / 10 else { continue }
                if old.hasPrefix(line) || line.hasPrefix(old) { continue }   // grew or shrank: real
                if keepsDigitEdits, digits(old) != digits(line) { continue }
                let s = similarity(old, line)
                if s > best { best = s; bestIndex = j }
            }
            if let j = bestIndex, best >= threshold {
                out[i] = previous[j]
                used.insert(j)
            }
        }
        return out
    }

    /// The line's digits in order.
    static func digits(_ s: String) -> [Character] { s.filter(\.isNumber) }

    /// 1 − edit distance / longer length, on Unicode scalars.
    static func similarity(_ a: String, _ b: String) -> Double {
        let x = Array(a.unicodeScalars), y = Array(b.unicodeScalars)
        let longer = max(x.count, y.count)
        guard longer > 0 else { return 1 }
        var row = Array(0...y.count)
        for i in 1...max(1, x.count) where !x.isEmpty {
            var prev = row[0]
            row[0] = i
            for j in 1...max(1, y.count) where !y.isEmpty {
                let cur = row[j]
                row[j] = x[i - 1] == y[j - 1] ? prev : 1 + min(prev, row[j], row[j - 1])
                prev = cur
            }
        }
        return 1 - Double(row[y.count]) / Double(longer)
    }
}
