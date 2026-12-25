import Foundation

/// "Fix automatically": tells a deliberate rejection of an automatic fix from an accidental one.
///
/// Watches the field after the latest automatic fix, and after Backspace restored the word:
/// - **Undo, then type on**: after the restore, the next word is typed after the kept word.
/// - **Delete and retype**: the fix (or the restored word) is deleted and exactly the typed word is
///   typed again, followed by a space or punctuation.
/// - **Undo, then leave**: the restored word is still there, with a space or punctuation after it,
///   when focus leaves or the field is emptied (message sent).
///
/// Not a rejection: backspacing past the start of the word (rephrasing the sentence), or typing a
/// different word in its place. Typing on past the fix itself ends the watch: the fix was kept so
/// far. It counts as kept (`takeKept`, which teaches the personal slip list) only once the field is
/// done with (focus left, or the field emptied): until then the user may still go back, delete it
/// and type the word as it was (`FixRetypeWatch`, then `forgetKept`).
///
/// Pure state; `AutocorrectFollowUp` feeds it the fix, the undo, and every read.
public struct FixRejectionWatch<Field: Hashable & Sendable>: Sendable {
    private struct Watch: Sendable {
        var field: Field
        /// The end of the text before the word (normalized), found again in later reads: reads are
        /// windows, so their start may move as the text grows.
        var anchor: String
        /// The anchor is the whole text before the word: later reads must start with it.
        var anchorIsStem: Bool
        var word: String
        var fix: String
        /// What followed the word when the fix went in: a fix made after the next word was typed
        /// ("nata jelly" → "that jelly") already has text after it, which is no sign it was kept.
        var trailing: String
        var undone = false
        /// Undone, and the last read showed the word intact with a boundary after it.
        var kept = false
    }

    private var watch: Watch?
    /// The fixes the user typed on past without undoing them, in the field `keptField`: kept once
    /// the field is done with.
    private var pendingKept: [(word: String, fix: String)] = []
    private var keptField: Field?
    /// Kept fixes due to be reported (`takeKept`).
    private var keptDue: [(word: String, fix: String)] = []
    static var maxPendingKept: Int { 32 }
    /// The fix of the last clean rejection returned.
    public private(set) var lastRejectedFix: String?
    static var anchorLength: Int { 32 }

    public init() {}

    public var isWatching: Bool { watch != nil }
    /// The field the watch or the fixes kept so far belong to: leaving it ends them (`leave`).
    public var watchedField: Field? { watch?.field ?? keptField }

    /// An automatic fix replaced `word + trailing` at the end of `beforeFix` with `fix + trailing`.
    /// A fix that only changed capitals is not watched: undoing or retyping it is no spelling verdict
    /// (`UndoneFix`), and keeping it teaches no slip.
    public mutating func fixApplied(field: Field, beforeFix: String, word: String, fix: String, trailing: String) {
        guard !UndoneFix.isCaseOnly(word, fix) else { watch = nil; return }
        let stem = Self.norm(String(beforeFix.dropLast(word.count + trailing.count)))
        let anchorIsStem = stem.count <= Self.anchorLength
        watch = Watch(field: field, anchor: anchorIsStem ? stem : String(stem.suffix(Self.anchorLength)),
                      anchorIsStem: anchorIsStem, word: Self.norm(word), fix: Self.norm(fix),
                      trailing: Self.norm(trailing))
    }

    /// Backspace straight after the fix restored `word`.
    public mutating func undone(field: Field, word: String) {
        guard var w = watch, w.field == field, w.word == Self.norm(word) else { return }
        w.undone = true
        w.kept = true
        watch = w
    }

    /// A read of the field. Returns the word when this read completes a clean rejection.
    public mutating func update(field: Field, before: String) -> String? {
        if let kf = keptField, kf != field || before.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            flushKept()  // another field, or this one emptied (message sent)
        }
        guard var w = watch else { return nil }
        guard w.field == field else { return leave() }
        let b = Self.norm(before)
        if w.undone, w.kept, b.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return finish()  // kept, then the message was sent
        }
        let rest: Substring
        if w.anchorIsStem {
            guard b.hasPrefix(w.anchor) else { return drop() }
            rest = b.dropFirst(w.anchor.count)
        } else {
            guard let found = Self.restAfterAnchor(in: b, anchor: w.anchor, word: w.word, fix: w.fix) else { return drop() }
            rest = found
        }
        // The fix is still in place: wait while it is the last word; typed on past it, it was kept.
        if !w.undone, Self.startsWord(rest, w.fix) {
            let after = rest.dropFirst(w.fix.count)
            // Only text typed past what was already there counts (deleting back over it is waiting too).
            if w.trailing.hasPrefix(after) { return nil }
            guard Self.wordFollows(after) else { return nil }
            noteKept(field: w.field, word: w.word, fix: w.fix)
            return drop()
        }
        if Self.startsWord(rest, w.word) {
            let after = rest.dropFirst(w.word.count)
            if after.isEmpty {
                w.kept = false  // retyped, or the trailing space deleted: not finished yet
                watch = w
                return nil
            }
            // Typed on after the word, or (fix still not undone) the word retyped and finished.
            if Self.wordFollows(after) || !w.undone { return finish() }
            w.kept = true
            watch = w
            return nil
        }
        // Deleting into the word, maybe to type it again.
        if rest.count < w.word.count, w.word.lowercased().hasPrefix(rest.lowercased()) {
            w.kept = false
            watch = w
            return nil
        }
        if !w.undone, rest.count < w.fix.count, w.fix.hasPrefix(rest) { return nil }  // deleting the fix
        return drop()  // something else typed in its place
    }

    /// The text after the anchor in `b`. Where the anchor's text comes up more than once (repeated
    /// text, a pasted copy), the latest place followed by the fix or the word (whole, or partly deleted)
    /// is the one; with none like that, the latest place.
    static func restAfterAnchor(in b: String, anchor: String, word: String, fix: String) -> Substring? {
        var places: [Substring] = []
        var searchEnd = b.endIndex
        while let r = b.range(of: anchor, options: .backwards, range: b.startIndex..<searchEnd) {
            places.append(b[r.upperBound...])
            guard r.lowerBound > b.startIndex else { break }
            searchEnd = b.index(before: r.upperBound)
        }
        guard let latest = places.first else { return nil }
        let lowerWord = word.lowercased()
        return places.first { rest in
            startsWord(rest, fix) || startsWord(rest, word)
                || (!rest.isEmpty && (lowerWord.hasPrefix(rest.lowercased()) || fix.hasPrefix(rest)))
        } ?? latest
    }

    /// The fix was rejected another way (`FixRetypeWatch`): a watch on it ends without counting again.
    public mutating func cancel(word: String, fix: String) {
        guard let w = watch, w.word.lowercased() == Self.norm(word).lowercased(),
              w.fix.lowercased() == Self.norm(fix).lowercased() else { return }
        watch = nil
    }

    /// A reread replaced this fix or put the word back as typed: that is Hunch's own change, so the fix
    /// was neither rejected nor kept by the user.
    public mutating func takenOverByReread(word: String, fix: String) {
        let w = Self.bare(word), f = Self.bare(fix)
        if let now = watch, Self.bare(now.word) == w, Self.bare(now.fix) == f { watch = nil }
        if let i = pendingKept.lastIndex(where: { Self.bare($0.word) == w && Self.bare($0.fix) == f }) {
            pendingKept.remove(at: i)
        }
    }

    /// Lowercased, without the marks and spaces after the word (`FixHistory` keeps those in its tail).
    private static func bare(_ s: String) -> String {
        var t = norm(s).lowercased()
        while let c = t.last, !isWordCharacter(c) { t.removeLast() }
        return t
    }

    /// Focus left the field: an undone word still kept counts. Ends the watch.
    public mutating func leave() -> String? {
        flushKept()
        guard let w = watch else { return nil }
        watch = nil
        guard w.undone && w.kept else { return nil }
        lastRejectedFix = w.fix
        return w.word
    }

    public mutating func reset() {
        watch = nil
        pendingKept = []
        keptField = nil
        keptDue = []
    }

    /// The automatic fixes the user kept (typed on past them, never undone, and still there when the
    /// field was done with): the word as typed and the fix. Each returned once.
    public mutating func takeKept() -> [(word: String, fix: String)] {
        defer { keptDue = [] }
        return keptDue
    }

    /// The fix was rejected after all (deleted and typed back as it was): it isn't kept.
    public mutating func forgetKept(word: String, fix: String) {
        let w = Self.norm(word).lowercased(), f = Self.norm(fix).lowercased()
        if let i = pendingKept.firstIndex(where: { $0.word.lowercased() == w && $0.fix.lowercased() == f }) {
            pendingKept.remove(at: i)
        }
    }

    private mutating func noteKept(field: Field, word: String, fix: String) {
        if keptField != field { flushKept() }
        keptField = field
        pendingKept.append((word, fix))
        if pendingKept.count > Self.maxPendingKept { keptDue.append(pendingKept.removeFirst()) }
    }

    private mutating func flushKept() {
        keptDue += pendingKept
        pendingKept = []
        keptField = nil
    }

    private mutating func finish() -> String? {
        defer { watch = nil }
        lastRejectedFix = watch?.fix
        return watch?.word
    }

    private mutating func drop() -> String? {
        watch = nil
        return nil
    }

    /// `rest` starts with `word` (ignoring case) as a whole word: nothing or a boundary after it.
    static func startsWord(_ rest: Substring, _ word: String) -> Bool {
        guard rest.count >= word.count, rest.prefix(word.count).lowercased() == word.lowercased() else { return false }
        return rest.dropFirst(word.count).first.map { !isWordCharacter($0) } ?? true
    }

    /// `after` (text right after a word) starts with a boundary and a new word was begun.
    static func wordFollows(_ after: Substring) -> Bool {
        guard let first = after.first, !isWordCharacter(first) else { return false }
        return after.contains(where: isWordCharacter)
    }

    static func isWordCharacter(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "'" || c == "’" }

    static func norm(_ s: String) -> String { CatchUpPlan.norm(s) }
}
