import Foundation

/// Where sentences end inside a line of typed text: shared by the decoder's stop rule (`TextRules`) and
/// the early-word bars (`EarlyLineFloor`).
public enum SentenceEnds {
    /// Lowercased abbreviations (without the final period) that do not end a sentence.
    public static let abbreviations: Set<String> = [
        "mr", "mrs", "ms", "dr", "prof", "sr", "jr", "st", "vs", "etc", "e.g", "i.e", "approx", "no",  // "no": see periodEnds
        "fig", "inc", "ltd", "co", "dept", "est", "a.m", "p.m", "u.s", "jan", "feb", "mar", "apr", "jun",
        "jul", "aug", "sep", "sept", "oct", "nov", "dec",
    ]

    static let terminators: Set<Character> = [".", "!", "?", "\u{2026}", "。", "！", "？"]
    static let closers: Set<Character> = ["\"", "'", ")", "]", "\u{201D}", "\u{2019}", "»", "」", "』", "）"]

    /// Whether a period right after `word` (the text since the last space) ends a sentence. Not after an
    /// abbreviation ("Dr.", "e.g.") or a capital initial ("J."); "no." does, except "No." inside a
    /// sentence ("see No. 5"), and so does a lowercase letter ("plan b.").
    public static func periodEnds(after word: String, startsSentence: Bool) -> Bool {
        var w = Substring(word)
        while let first = w.first, !(first.isLetter || first.isNumber) { w = w.dropFirst() }
        let lower = w.lowercased()
        if lower == "no" { return w == "no" || startsSentence }
        if abbreviations.contains(lower) { return false }
        if w.count == 1, let c = w.first, c.isLetter { return c.isLowercase }
        return true
    }

    /// The part of `line` after its last finished sentence: the whole line when none is finished. A sentence
    /// is finished once whitespace (or the next full-width character) follows its end mark. A one- or
    /// two-digit number with a period ("2. milk") is a list number, not an end.
    public static func lastSentence(of line: Substring) -> Substring {
        var start = line.startIndex      // of the current sentence
        var tokenStart = line.startIndex
        var i = line.startIndex
        while i < line.endIndex {
            let c = line[i]
            let next = line.index(after: i)
            if c.isWhitespace {
                if tokenStart < i, ends(line[tokenStart..<i], startsSentence: isBlank(line[start..<tokenStart])) { start = next }
                tokenStart = next
            } else if c == "。" || c == "！" || c == "？" {
                start = next
                tokenStart = next
            }
            i = next
        }
        return line[start...]
    }

    private static func isBlank(_ s: Substring) -> Bool { s.allSatisfy(\.isWhitespace) }

    private static func ends(_ token: Substring, startsSentence: Bool) -> Bool {
        var t = token
        while let last = t.last, closers.contains(last) { t = t.dropLast() }
        guard let last = t.last, terminators.contains(last) else { return false }
        guard last == "." else { return true }
        let word = t.dropLast()
        if word.isEmpty { return false }
        if word.last == "." { return true }   // "wait..."
        if word.count <= 2, word.allSatisfy(\.isNumber) { return false }
        return periodEnds(after: String(word), startsSentence: startsSentence)
    }
}
