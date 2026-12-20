import Foundation

/// First names and places autocorrect treats as names (`NameListData.swift`, built by
/// `scripts/make-name-list.py`): about 16.5k protected words, never changed into another word on any
/// autocorrect path and capitalized with Auto-capitalization on ("skylar" → "Skylar"), and about 1.5k
/// ambiguous ones, one slip from a common word ("clint" ← client), where the model decides in context.
/// Everyday words that are also names (will, grace, hazel) and words of 3 letters or fewer are not
/// listed: those count as names only once seen on screen or learned. The list is never a source of fixes.
public enum NameList {
    static let builtIn: Set<String> = Set(builtInText.split(whereSeparator: \.isWhitespace).map(String.init))
    static let ambiguous: Set<String> = Set(ambiguousText.split(whereSeparator: \.isWhitespace).map(String.init))

    /// A listed name or place one slip from a common word ("clint" ← client, "paris" ← pairs): not
    /// protected and not capitalized on its own; the model decides in context between the name and the
    /// word (`CorrectionFinder.ambiguousName`).
    public static func isAmbiguous(_ word: String) -> Bool {
        let w = bare(word)
        return w.count >= 4 && ambiguous.contains(w)
    }

    /// Whether `word` (any case, with or without a possessive "'s") is a protected name or place: never
    /// changed into another word. Ambiguous names (`isAmbiguous`) are not.
    public static func contains(_ word: String) -> Bool {
        let w = bare(word)
        return w.count >= 4 && builtIn.contains(w)
    }

    /// The word with its capital, keeping a possessive ("skylar's" → "Skylar's"). Each part of a
    /// hyphenated name keeps its own case ("ji-hoon" → "Ji-hoon").
    public static func capitalized(_ word: String) -> String {
        guard let first = word.first else { return word }
        return first.uppercased() + word.dropFirst()
    }

    /// Lowercase, curly apostrophe made straight, possessive dropped.
    static func bare(_ word: String) -> String {
        var w = word.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        if w.hasSuffix("'s") { w.removeLast(2) }
        return w
    }
}

/// A word the writer capitalized themselves mid-sentence ("Skylar", "Clint", "McKinsey"): meant as a name,
/// so no autocorrect path touches it (the user, 2026-12-14), whatever Auto-capitalization is set to. Not a
/// capital at the start of a sentence (grammar), not "I" and its contractions, not a capital slip
/// ("THe", "NASA": the second letter is a capital too).
public enum ManualCapital {
    /// `token`: the word as typed, punctuation around it allowed. `before`: the text before it.
    public static func isName(_ token: String, before: Substring) -> Bool {
        guard hasNameShape(token) else { return false }
        // Leading quotes and brackets belong to the text before the word.
        var head = before
        let lead = token.prefix { !$0.isLetter && !$0.isNumber }
        if !lead.isEmpty { head += lead }
        return !CapitalFix.startsSentence(before: head)
    }

    /// The word alone looks capitalized by hand ("Clint", not "clint", "THe", "I'm"); `isName` also needs it
    /// mid-sentence. Cheap: check it before building the text before the word.
    public static func hasNameShape(_ token: String) -> Bool {
        let core = token.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.symbols)
            .subtracting(CharacterSet(charactersIn: "'’-")))
        var it = core.makeIterator()
        guard let c0 = it.next(), let c1 = it.next(), c0.isUppercase, c1.isLowercase || c1 == "'" || c1 == "’" else {
            return false
        }
        let lower = core.lowercased().replacingOccurrences(of: "’", with: "'")
        return !(lower == "i" || lower.hasPrefix("i'"))
    }
}
