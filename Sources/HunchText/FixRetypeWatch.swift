import Foundation

/// "Delete and retype": the user deleted a word Hunch changed and typed it back as they first typed it.
/// That is a deliberate rejection, wherever the fix is in the field (the user, 2026-12-12): the word then
/// stays as typed for the rest of the field.
///
/// Fed every fix the user's own edit reached into while it was still tracked (`FixHistory`, its
/// underline): instant fixes, rereads' changes, fixes far back in the line or long typed past. Each
/// is found again by the text right before it (its anchor) in the whole text around the caret:
/// - **Rejected**: the word as typed is back at the anchor, after the word there was deleted or
///   partly deleted (so a read lagging behind the fix is never taken for a retype), and it is
///   finished: text follows it (back in the line), or the caret moved on. Still at the end of the
///   text with the caret right after it, it waits (`pending`): focus leaving or the field emptied
///   (message sent) counts then.
/// - **Not a rejection**: the fix typed back, another word typed in its place, the word left half
///   deleted. The watch ends.
///
/// Where the anchor isn't in the text (deleted further back, to retype more), the watch waits.
/// Pure state; `AutocorrectFollowUp` feeds it the history's edited-away fixes and every read.
public struct FixRetypeWatch<Field: Hashable & Sendable>: Sendable {
    public struct Rejection: Sendable, Equatable {
        public var id: Int
        /// What the user typed (normalized), and what Hunch had made of it.
        public var original: String
        public var replacement: String
        /// Made by "Apply Corrections Automatically" (not the user's own pick with Tab).
        public var automatic: Bool
    }

    struct Watch: Sendable {
        var id: Int
        var anchor: String
        /// The anchor is the whole text before the fix: it must start the text.
        var anchorIsStem: Bool
        var original: String
        var replacement: String
        var automatic: Bool
        /// A read showed the word deleted or partly deleted since.
        var gapSeen = false
        /// The last read showed the word as typed back at the end of the text, the caret right after it.
        var atEnd = false
    }

    public static var capacity: Int { 8 }

    private var field: Field?
    private var watches: [Watch] = []

    public init() {}

    public var isEmpty: Bool { watches.isEmpty }
    public var watchedField: Field? { watches.isEmpty ? nil : field }

    /// The user's edit reached into `fix` (it left `FixHistory`). A fix of capitals only is not
    /// watched: retyping it says nothing about spelling (`UndoneFix`).
    public mutating func edited(field: Field, fix: RecordedFix) {
        guard !UndoneFix.changedWords(original: fix.original, replacement: fix.replacement).isEmpty else { return }
        if self.field != field {
            watches = []
            self.field = field
        }
        watches.removeAll { $0.id == fix.id }
        watches.append(Watch(id: fix.id, anchor: Self.norm(fix.anchor), anchorIsStem: fix.anchor.count < Self.anchorLength,
                             original: Self.norm(fix.original), replacement: Self.norm(fix.replacement),
                             automatic: fix.automatic))
        if watches.count > Self.capacity { watches.removeFirst(watches.count - Self.capacity) }
    }

    /// A read of the field: the text `before` and `after` the caret. Returns the fixes this read
    /// shows rejected.
    public mutating func update(field: Field, before: String, after: String = "") -> [Rejection] {
        guard !watches.isEmpty else { return [] }
        guard self.field == field else {
            reset()
            return []
        }
        let b = Self.norm(before), a = Self.norm(after)
        if b.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && a.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return leave()  // emptied: the message was sent
        }
        let text = Array(b + a)
        let caret = b.count
        var rejected: [Rejection] = []
        watches = watches.compactMap { watch in
            var w = watch
            switch Self.look(w, text: text, caret: caret) {
            case .original(let atEnd):
                w.atEnd = atEnd
                if w.gapSeen, !atEnd {
                    rejected.append(Self.rejection(w))
                    return nil
                }
                return w
            case .fix, .other:
                return nil
            case .partial:
                w.gapSeen = true
                w.atEnd = false
                return w
            case .noAnchor:
                w.atEnd = false
                return w
            }
        }
        return rejected
    }

    /// Focus left the field: a word typed back that the caret is still right after counts. Ends
    /// every watch.
    public mutating func leave() -> [Rejection] {
        let out = watches.filter { $0.gapSeen && $0.atEnd }.map(Self.rejection)
        reset()
        return out
    }

    /// The words typed back that wait at the end of the text (the caret right after them), lowercased:
    /// a reread at a pause must leave them alone already. Only the words the fix changed ("and nata"
    /// → "and that": "nata").
    public func pending(field: Field) -> Set<String> {
        guard self.field == field else { return [] }
        return Set(watches.filter { $0.gapSeen && $0.atEnd }.flatMap {
            UndoneFix.changedWords(original: $0.original, replacement: $0.replacement).map { $0.word.lowercased() }
        })
    }

    /// The rejection was counted another way (`FixRejectionWatch`): this watch ends.
    public mutating func cancel(original: String, replacement: String) {
        let o = Self.norm(original).lowercased(), r = Self.norm(replacement).lowercased()
        watches.removeAll { $0.original.lowercased() == o && $0.replacement.lowercased() == r }
    }

    public mutating func reset() {
        watches = []
        field = nil
    }

    // MARK: Finding the fix again

    enum Look: Equatable {
        /// The word as typed is back; `atEnd`: it ends the text and the caret is right after it.
        case original(atEnd: Bool)
        /// The fix is in place (typed back).
        case fix
        /// The word deleted, or partly typed again, with the caret in it.
        case partial
        /// Something else in its place.
        case other
        case noAnchor
    }

    static func look(_ w: Watch, text: [Character], caret: Int) -> Look {
        let places = anchorEnds(w, in: text)
        guard !places.isEmpty else { return .noAnchor }
        let looks = places.map { look(w, at: $0, text: text, caret: caret) }
        // Where the anchor's text comes up more than once: the place that holds the word as typed,
        // then one being retyped, then the fix; else the latest.
        for wanted in [Look.original(atEnd: true), .original(atEnd: false), .partial, .fix] {
            if looks.contains(wanted) { return wanted }
        }
        return looks.first ?? .other
    }

    /// The ends of the anchor in `text`, latest first.
    static func anchorEnds(_ w: Watch, in text: [Character]) -> [Int] {
        let anchor = Array(w.anchor)
        if w.anchorIsStem { return text.starts(with: anchor) ? [anchor.count] : [] }
        guard !anchor.isEmpty, text.count >= anchor.count else { return [] }
        var ends: [Int] = []
        var i = text.count - anchor.count
        while i >= 0 {
            if text[i] == anchor[0], Array(text[i..<(i + anchor.count)]) == anchor { ends.append(i + anchor.count) }
            i -= 1
        }
        return ends
    }

    static func look(_ w: Watch, at start: Int, text: [Character], caret: Int) -> Look {
        let rest = text[start...]
        if startsWord(rest, w.original) {
            let end = start + w.original.count
            return .original(atEnd: end == text.count && caret == end)
        }
        if startsWord(rest, w.replacement) { return .fix }
        guard caret >= start else { return .other }
        let typed = String(text[start..<caret]).lowercased()
        // The text from the caret on must not run on into a word (a word typed into the middle of another).
        if caret < text.count, isWordCharacter(text[caret]), !typed.isEmpty { return .other }
        if w.original.lowercased().hasPrefix(typed) || w.replacement.lowercased().hasPrefix(typed) { return .partial }
        return .other
    }

    /// `rest` starts with `word` (ignoring case) as a whole word: nothing or a boundary after it.
    static func startsWord(_ rest: ArraySlice<Character>, _ word: String) -> Bool {
        let w = Array(word)
        guard rest.count >= w.count, String(rest.prefix(w.count)).lowercased() == word.lowercased() else { return false }
        let next = rest.index(rest.startIndex, offsetBy: w.count)
        return next == rest.endIndex || !isWordCharacter(rest[next])
    }

    static func rejection(_ w: Watch) -> Rejection {
        Rejection(id: w.id, original: w.original, replacement: w.replacement, automatic: w.automatic)
    }

    static var anchorLength: Int { 32 }
    static func isWordCharacter(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "'" || c == "’" }
    static func norm(_ s: String) -> String { CatchUpPlan.norm(s) }
}
