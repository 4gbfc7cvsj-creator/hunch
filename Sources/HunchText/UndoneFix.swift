import Foundation

/// What an undone fix leaves behind. Undoing a spelling fix keeps the word as typed for the rest of the
/// field; undoing a fix that only changed capitals ("i" → "I", "monday" → "Monday") says nothing about
/// spelling, so capitals keep being fixed there and nothing is learned from it (the user, 2026-12-11).
public enum UndoneFix {
    /// `replacement` differs from `original` only in upper and lower case.
    public static func isCaseOnly(_ original: String, _ replacement: String) -> Bool {
        let a = CatchUpPlan.norm(original), b = CatchUpPlan.norm(replacement)
        return a != b && a.lowercased() == b.lowercased()
    }

    /// The typed words an undone change keeps as typed in the field: all of them, except a word whose
    /// change only touched its capitals (matched word for word when the change kept the word count).
    public static func keptWords(original: String, replacement: String) -> [String] {
        let typed = original.split(whereSeparator: \.isWhitespace).map(String.init)
        let fixed = replacement.split(whereSeparator: \.isWhitespace).map(String.init)
        guard typed.count == fixed.count else { return typed }
        return zip(typed, fixed).filter { !isCaseOnly($0, $1) }.map(\.0)
    }

    /// The typed words a fix of `original` to `replacement` changed, each with what it became: a fix
    /// can span words the finder only took along ("and nata" → "and that": just "nata", to "that").
    /// Same word count: word for word, leaving out words unchanged or changed only in capitals.
    /// Otherwise (a split or join, or `replacement` with text after the fix): the typed words that
    /// don't appear in `replacement`, with no single word as their fix.
    public static func changedWords(original: String, replacement: String) -> [(word: String, fix: String?)] {
        let typed = original.split(whereSeparator: \.isWhitespace).map(String.init)
        let fixed = replacement.split(whereSeparator: \.isWhitespace).map(String.init)
        let key = { (w: String) in CatchUpPlan.norm(w).lowercased() }
        if typed.count == fixed.count {
            return zip(typed, fixed).filter { key($0) != key($1) }.map { (word: $0.0, fix: $0.1) }
        }
        let after = Set(fixed.map(key))
        return typed.filter { !after.contains(key($0)) }.map { (word: $0, fix: nil) }
    }

    /// A fix of `original` to `replacement` would change one of the `kept` words (lowercased) again.
    /// A finding can span several words ("nata to" → "that to"): a word kept as typed is checked
    /// inside it, not only as the whole span. Same word count: word for word, and only a word whose
    /// letters change counts (capitals aside); otherwise any kept word in the span.
    public static func changesKept(original: String, replacement: String, kept: Set<String>) -> Bool {
        guard !kept.isEmpty else { return false }
        let kept = Set(kept.map { CatchUpPlan.norm($0).lowercased() })
        let typed = original.split(whereSeparator: \.isWhitespace).map { CatchUpPlan.norm(String($0)).lowercased() }
        guard typed.contains(where: kept.contains) else { return false }
        let fixed = replacement.split(whereSeparator: \.isWhitespace).map { CatchUpPlan.norm(String($0)).lowercased() }
        guard typed.count == fixed.count else { return true }
        return zip(typed, fixed).contains { kept.contains($0) && $0 != $1 }
    }

    /// `found` without the fixes that would change a kept word again: a proposal that would is
    /// dropped; a waiting typo keeps only the candidates that leave them alone (none left: dropped).
    public static func sparing(_ found: CorrectionFinding?, kept: Set<String>) -> CorrectionFinding? {
        guard !kept.isEmpty, let found else { return found }
        switch found {
        case .fix(let p):
            return changesKept(original: p.misspelled, replacement: p.replacement, kept: kept) ? nil : found
        case .ambiguous(var t):
            let ok = { (c: String) in !changesKept(original: t.misspelled, replacement: c, kept: kept) }
            t.candidates = t.candidates.filter(ok)
            guard !t.candidates.isEmpty else { return nil }
            if let f = t.fallback, !ok(f) { t.fallback = nil }
            if let p = t.preferred, !ok(p) { t.preferred = nil }
            return .ambiguous(t)
        }
    }
}
