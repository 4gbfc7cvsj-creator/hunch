import Foundation

/// Strong's rescan (`docs/features/strong-rescan.md`): after a pass that changed something, while the
/// held text (its changes applied in memory, nothing shown) still has a word that is no real word, the
/// same request runs again on the held text, up to `maxScans` scans in all. Each later answer is
/// guarded against what was typed (`FieldRewrite.edits` from the original target), so small changes
/// can't pile up across scans; the last result taken goes in once. Shared by the app and `hunch-eval`.
public enum RewriteRescan {
    /// Scans in all, the first included.
    public static let maxScans = 3
    /// Time for the later scans together; a later scan starts only while the time so far plus the
    /// last scan's time stays within it.
    public static let laterScansCap: Duration = .seconds(2)

    /// Whether `text` has a word the real-word check doesn't know. Not counted: text inside `"…"`,
    /// `“…”`, `‘…’` or `` `…` ``; tokens with digits, `@` or `/`; a lowercase word known with a capital
    /// (`paris`); words in `kept` (lowercased: words on screen and words the user put back, which no
    /// pass changes, so another scan can't help); and the last `heldTail` UTF-16 units (the unfinished
    /// word at the caret).
    public static func hasNonword(_ text: String, heldTail: Int = 0, kept: Set<String> = [],
                                  skipsQuotes: Bool = true, isKnownWord: (String) -> Bool) -> Bool {
        let units = Array(text.utf16)
        let end = max(0, units.count - max(0, heldTail))
        let checked = heldTail > 0 ? String(decoding: units[..<end], as: UTF16.self) : text
        var outside = ""
        var closer: Character?
        for ch in checked {
            if let c = closer {
                if ch == c { closer = nil }
                outside.append(" ")
                continue
            }
            guard skipsQuotes else { outside.append(ch); continue }
            switch ch {
            case "\"": closer = "\""
            case "“": closer = "”"
            case "‘": closer = "’"
            case "`": closer = "`"
            default: outside.append(ch); continue
            }
            outside.append(" ")
        }
        for token in outside.split(whereSeparator: \.isWhitespace) {
            if token.contains(where: { $0.isNumber || $0 == "@" || $0 == "/" }) { continue }
            let word = token.trimmingCharacters(in: .punctuationCharacters.union(.symbols))
            if word.isEmpty || !word.contains(where: \.isLetter) || kept.contains(word.lowercased()) { continue }
            if !isKnownWord(word), !isKnownWord(word.prefix(1).uppercased() + word.dropFirst()) { return true }
        }
        return false
    }

    /// The target's text with `edits` (field offsets) applied.
    public static func heldText(_ edits: [RewriteEdit], on target: RewriteTarget) -> String {
        let all = FieldRewrite.apply(edits, to: target.before + target.text)
        return String(decoding: Array(all.utf16).dropFirst(target.before.utf16.count), as: UTF16.self)
    }

    /// The target a later scan sends: the held text in place of the typed one (same start, same text
    /// before it, same unfinished word at the caret, which no pass changes).
    public static func heldTarget(_ held: String, from target: RewriteTarget) -> RewriteTarget {
        RewriteTarget(text: held, start: target.start, before: target.before, heldTail: target.heldTail)
    }

    /// Whether another scan runs after a result whose held text is `held`: only when that result
    /// changed something and a non-word is left outside the unfinished word and the kept words
    /// (`RewriteOptions.keptWords`).
    public static func wantsScan(after result: FieldRewrite.Result, held: String, target: RewriteTarget,
                                 kept: Set<String> = [], skipsQuotes: Bool = true,
                                 isKnownWord: (String) -> Bool) -> Bool {
        !result.edits.isEmpty && hasNonword(held, heldTail: target.heldTail, kept: kept, skipsQuotes: skipsQuotes,
                                            isKnownWord: isKnownWord)
    }

    /// What a later scan's answer does to the chain.
    public enum Step: Equatable, Sendable {
        /// The guard threw out every change: the earlier result stands, the chain stops.
        case dropped
        /// Taken; `held` is the target's text with `result` applied. `changed`: false when the held text
        /// is the same as before this scan (the chain stops).
        case taken(result: FieldRewrite.Result, held: String, changed: Bool)
    }

    /// A later scan's answer `revised` (to the held text `previousHeld`), combined with the original
    /// `target`: its changes from what was typed, under the same rules and limits.
    public static func combine(revised: String, target: RewriteTarget, previousHeld: String,
                               options: RewriteOptions) -> Step {
        let combined = FieldRewrite.edits(target: target, revised: revised, options: options)
        guard !combined.edits.isEmpty else { return .dropped }
        let held = heldText(combined.edits, on: target)
        return .taken(result: combined, held: held, changed: held != previousHeld)
    }
}
