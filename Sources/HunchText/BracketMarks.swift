import Foundation

/// Brackets and quote marks a rewrite may not add (crunch job 123: strong autocorrect closed a `(` or
/// `"` the writer left open on purpose, or hadn't typed yet). Pure.
enum BracketMarks {
    /// One kind of mark: its openers and closers (a straight quote is both).
    struct Family {
        let openers: Set<Character>
        let closers: Set<Character>
    }

    static let families: [Family] = [
        Family(openers: ["(", "（"], closers: [")", "）"]),
        Family(openers: ["[", "【", "〔"], closers: ["]", "】", "〕"]),
        Family(openers: ["{"], closers: ["}"]),
        Family(openers: ["\"", "\u{201C}", "\u{201E}", "\u{00AB}"], closers: ["\"", "\u{201D}", "\u{00BB}"]),
        Family(openers: ["'", "\u{2018}", "\u{201A}", "\u{2039}"], closers: ["'", "\u{2019}", "\u{203A}"]),
        Family(openers: ["「", "『", "《", "〈"], closers: ["」", "』", "》", "〉"]),
    ]

    /// `replacement` without the marks it has beyond `original`'s, family by family: an added
    /// closer comes off from the end, an added opener from the start; a straight quote (both) from
    /// the end. An apostrophe inside a word (`don't`) is no quote mark.
    static func withoutAdded(original: String, replacement: String) -> String {
        var chars = Array(replacement)
        let typed = Array(original)
        for f in families {
            var surplus = count(in: chars, f) - count(in: typed, f)
            guard surplus > 0 else { continue }
            let onlyClose = f.closers.subtracting(f.openers), onlyOpen = f.openers.subtracting(f.closers)
            var closers = min(surplus, max(0, count(in: chars, f, onlyClose) - count(in: typed, f, onlyClose)))
            surplus -= closers
            var openers = min(surplus, max(0, count(in: chars, f, onlyOpen) - count(in: typed, f, onlyOpen)))
            surplus -= openers
            removeFromEnd(&chars, f, onlyClose, &closers)
            removeFromStart(&chars, f, onlyOpen, &openers)
            removeFromEnd(&chars, f, f.openers.union(f.closers), &surplus)
        }
        // A mark taken off between two words leaves one space, not two.
        var out = String(chars)
        while out.contains("  ") && !replacement.contains("  ") { out = out.replacingOccurrences(of: "  ", with: " ") }
        return out
    }

    private static func removeFromEnd(_ chars: inout [Character], _ f: Family, _ set: Set<Character>, _ n: inout Int) {
        var i = chars.count - 1
        while n > 0, i >= 0 {
            if set.contains(chars[i]), !isQuoteInsideWord(chars, i) { chars.remove(at: i); n -= 1 }
            i -= 1
        }
    }

    private static func removeFromStart(_ chars: inout [Character], _ f: Family, _ set: Set<Character>, _ n: inout Int) {
        var i = 0
        while n > 0, i < chars.count {
            if set.contains(chars[i]), !isQuoteInsideWord(chars, i) { chars.remove(at: i); n -= 1 } else { i += 1 }
        }
    }

    private static func count(in chars: [Character], _ f: Family, _ set: Set<Character>? = nil) -> Int {
        let marks = set ?? f.openers.union(f.closers)
        return chars.indices.filter { marks.contains(chars[$0]) && !isQuoteInsideWord(chars, $0) }.count
    }

    private static func isQuoteInsideWord(_ chars: [Character], _ i: Int) -> Bool {
        guard ["'", "\u{2019}"].contains(chars[i]), i > 0, i + 1 < chars.count else { return false }
        return chars[i - 1].isLetter && chars[i + 1].isLetter
    }
}
