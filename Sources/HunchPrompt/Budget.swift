import Foundation
import HunchCore

/// Token-budget helpers for framers. All truncation happens at word boundaries (or between CJK
/// characters); framer markers are never passed through these, so a marker is never split.
enum Budget {
    /// Character offsets where `text` may be cut: the start, after any whitespace run, and on
    /// either side of a CJK character.
    static func cutPoints(_ chars: [Character]) -> [Int] {
        var points: [Int] = [0]
        if chars.isEmpty { return points }
        for i in 1..<chars.count {
            let prev = chars[i - 1], cur = chars[i]
            if (prev.isWhitespace && !cur.isWhitespace) || TextClass.isCJK(prev) || TextClass.isCJK(cur) {
                points.append(i)
            }
        }
        return points
    }

    /// The longest suffix of `text` starting at a cut point whose token count is ≤ `maxTokens`.
    /// Falls back to a character-level cut when no word boundary fits (one enormous word).
    static func tail(_ text: String, maxTokens: Int, counter: any TokenCounting) -> String {
        if text.isEmpty || maxTokens <= 0 { return maxTokens <= 0 ? "" : text }
        if counter.tokenCount(text) <= maxTokens { return text }
        let chars = Array(text)
        let points = cutPoints(chars)
        if let best = earliestFitting(points, chars: chars, maxTokens: maxTokens, counter: counter) {
            return String(chars[best...])
        }
        let all = Array(0...chars.count)
        if let best = earliestFitting(all, chars: chars, maxTokens: maxTokens, counter: counter) {
            return String(chars[best...])
        }
        return ""
    }

    /// Line-anchored tail for screen text (`PromptCacheSwitches.screenLineWindow`, on by default): the
    /// block starts at a whole line, and stays at `anchor` (the line it started at last time) while the text from there
    /// fits, so new lines at the end don't move its start and the cached prompt before them stays
    /// valid. When the text from `anchor` no longer fits (or `anchor` is gone), it starts at the
    /// earliest line whose tail fits in `headroom` of `maxTokens`, leaving room for the next lines.
    /// Falls back to `tail` when even the last line doesn't fit. Returns the text and its first line.
    ///
    /// With `speakerRuns` (crunch job 27) a chat screen says a side's label only at the start of that
    /// speaker's run; a cut inside a run gives its first line the run's label back ("Them: …"), so the
    /// model still knows who speaks. `firstLine` stays the line as it was in `text`.
    static func tailLines(_ text: String, maxTokens: Int, anchor: String?, headroom: Double = 0.9,
                          speakerRuns: Bool = PromptCacheSwitches.speakerRuns,
                          counter: any TokenCounting) -> (text: String, firstLine: String?) {
        if text.isEmpty || maxTokens <= 0 { return (maxTokens <= 0 ? "" : text, nil) }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let carried = speakerRuns ? runLabels(lines) : nil
        func from(_ i: Int) -> String {
            let tail = lines[i...].joined(separator: "\n")
            guard i > 0, let label = carried?[i] else { return tail }
            return label + ": " + tail
        }
        if counter.tokenCount(text) <= maxTokens { return (text, lines.first.map(String.init)) }
        if let anchor, !anchor.isEmpty, let i = lines.firstIndex(where: { $0 == anchor }) {
            let tail = from(i)
            if counter.tokenCount(tail) <= maxTokens { return (tail, anchor) }
        }
        let room = max(1, Int(Double(maxTokens) * headroom))
        // Earliest line start whose tail fits `room` (token counts shrink as the start moves down).
        var lo = 0, hi = lines.count - 1, found: Int?
        while lo <= hi {
            let mid = (lo + hi) / 2
            if counter.tokenCount(from(mid)) <= room { found = mid; hi = mid - 1 } else { lo = mid + 1 }
        }
        if let found { return (from(found), String(lines[found])) }
        return (tail(text, maxTokens: maxTokens, counter: counter), nil)
    }

    /// For each line of a chat screen that continues a speaker's run without a label, that run's
    /// label; nil when the text has no "Me:"/"Them:" line (not a labeled chat). Lines that carry a
    /// label of their own, and lines before the first label, get none.
    static func runLabels(_ lines: [Substring]) -> [Int: String]? {
        let own = lines.map { SpeakerLabel.lineLabel($0) }
        guard own.contains(where: { $0.map(SpeakerLabel.sideLabels.contains) ?? false }) else { return nil }
        let labels = SpeakerLabel.labels(inScreen: lines.joined(separator: "\n"))
        var out: [Int: String] = [:]
        var current: String?
        for (i, label) in own.enumerated() {
            if let label, labels.contains(label) { current = label; continue }
            if let current, !lines[i].trimmingCharacters(in: .whitespaces).isEmpty { out[i] = current }
        }
        return out
    }

    /// Binary search for the earliest start offset whose suffix fits (token counts shrink as the
    /// start moves right).
    private static func earliestFitting(_ starts: [Int], chars: [Character], maxTokens: Int,
                                        counter: any TokenCounting) -> Int? {
        var lo = 0, hi = starts.count - 1, found: Int?
        while lo <= hi {
            let mid = (lo + hi) / 2
            let start = starts[mid]
            if start < chars.count, counter.tokenCount(String(chars[start...])) <= maxTokens {
                found = start
                hi = mid - 1
            } else {
                lo = mid + 1
            }
        }
        return found
    }

    /// The longest prefix of `text` ending at a word boundary whose token count is ≤ `maxTokens`.
    static func head(_ text: String, maxTokens: Int, counter: any TokenCounting) -> String {
        if maxTokens <= 0 || text.isEmpty { return "" }
        if counter.tokenCount(text) <= maxTokens { return text }
        let chars = Array(text)
        // Ends: offsets right before a cut point (excluding 0), trimmed of trailing whitespace.
        let ends = cutPoints(chars).dropFirst().map { $0 }
        var lo = 0, hi = ends.count - 1, found: Int?
        while lo <= hi {
            let mid = (lo + hi) / 2
            let piece = trimmedEnd(chars[..<ends[mid]])
            if counter.tokenCount(piece) <= maxTokens {
                found = mid
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        if let found { return trimmedEnd(chars[..<ends[found]]) }
        return ""
    }

    private static func trimmedEnd(_ slice: ArraySlice<Character>) -> String {
        var end = slice.endIndex
        while end > slice.startIndex, slice[end - 1].isWhitespace { end -= 1 }
        return String(slice[slice.startIndex..<end])
    }
}

/// Text that came from the user, a field, or the screen, cleaned for a single prompt block.
func cleaned(_ text: String?) -> String? {
    guard let text else { return nil }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
}
