import Foundation

/// Whether Command+Z is Hunch's after its last change to the field, and which fix it puts back
/// (autocorrect "undo a fix later"; the TextEdit hand test, 2026-12-12, finding U-B).
///
/// Right after Hunch changes the text (a fix, a reread's change, an undo), Command+Z puts back the
/// newest fix still tracked, and again for the one before, while nothing was typed. Fixes that land
/// late (a fix over two words, a Strong reread, the scored path) nearly always have a key after them,
/// so the window also stays open by **position**, never by time, while the user types on:
/// - only typed characters reached the app since Hunch's change (Return, Backspace, Delete, arrows,
///   Tab or any shortcut close it: the monitor and `key(isCharacter:)` both end it);
/// - every read since shows text only added at the end (a deletion or an edit elsewhere closes it);
/// - nothing typed since holds a line break;
/// - the newest tracked fix (`FixHistory`, still underlined) ends at most `maxReach` characters
///   before the caret. Only that newest fix: an older one, or one further back, is the app's
///   Command+Z.
///
/// Putting the fix back types the text after it again (`FixHistory.revertPlan` keeps the tail).
/// Pure: fed Hunch's change, every key the app gets and every read.
public struct CommandZWindow: Sendable, Equatable {
    /// How far the end of the newest fix may be from the caret once the user typed on: about one
    /// short word with the space or punctuation on both sides. The fix "becuase mnoday" landing 0.4 s
    /// after the space, with "w" typed since, ends 2 characters back (" w"); a 5-letter word and its
    /// spaces is 7. English words average under 5 letters, so 8 covers one short word typed on after
    /// a late fix, while a second word (another 4–6 characters and a space) puts it out of reach,
    /// where a Command+Z is more likely meant for the user's own typing.
    public static var maxReach: Int { 8 }

    /// The text before the caret right after Hunch's change.
    public let home: String
    /// The text before the caret at the last read (or `home`).
    public private(set) var last: String
    /// A character was typed since Hunch's change (reported by a key or seen in a read).
    public private(set) var typedOn = false
    /// Why it closed (nil: still open). Once closed it stays closed until Hunch's next change.
    public private(set) var closed: Close?

    public enum Close: String, Sendable, Equatable {
        /// Return, Backspace, an arrow, Tab, a shortcut: anything but a typed character.
        case otherKey = "a key"
        /// A read showed text removed or changed, not only added at the end.
        case textChanged = "text or caret moved"
        /// A line break was typed.
        case newline = "a new line"
        /// A selection, or another field.
        case moved = "selection or field"
    }

    public init(home: String) {
        self.home = home
        self.last = home
    }

    public var isOpen: Bool { closed == nil }

    /// A key reached the app. Only a typed character keeps the window open.
    public mutating func key(isCharacter: Bool) {
        guard isOpen else { return }
        if isCharacter { typedOn = true } else { closed = .otherKey }
    }

    /// A read of the field (the same field: another one is `close(.moved)`).
    public mutating func read(before: String, selectionLength: Int) {
        guard isOpen else { return }
        guard selectionLength == 0 else { closed = .moved; return }
        if Self.norm(before) == Self.norm(last) { return }
        guard let added = Self.appended(from: last, to: before) else {
            // Not typing on: also before the first key, where the old window compared to `home`
            // over what both reads cover.
            if !typedOn, CatchUpPlan.unchanged(before: before, originalBefore: home) { return }
            closed = .textChanged
            return
        }
        if added.contains(where: \.isNewline) { closed = .newline; return }
        typedOn = true
        last = before
    }

    public mutating func close(_ why: Close) {
        if isOpen { closed = why }
    }

    /// What Command+Z puts back now.
    public enum Target: Equatable, Sendable {
        /// Nothing typed since Hunch's change: the newest fix that still matches (the old window,
        /// stepping back through older fixes one Command+Z at a time).
        case newestMatching
        /// Typed on: exactly this fix, the newest one, in reach. Its tail is typed again after it.
        case fix(RecordedFix)
        /// The app's Command+Z.
        case none(String)
    }

    /// `newest`: the newest fix tracked in the field (`FixHistory.entries.last`), `before`: the text
    /// before the caret now (the read the undo works from).
    public func target(newest: RecordedFix?, before: String) -> Target {
        if let closed { return .none(closed.rawValue) }
        guard typedOn else { return .newestMatching }
        guard let fix = newest else { return .none("no fix tracked") }
        guard before.hasSuffix(fix.span), FixHistory<Int>.anchorHolds(fix, before: before) else {
            return .none("the newest fix changed")
        }
        let tail = fix.tail
        if tail.contains(where: \.isNewline) { return .none("a new line after the fix") }
        guard tail.count <= Self.maxReach else { return .none("out of reach (\(tail.count) after the fix)") }
        return .fix(fix)
    }

    /// After a fix was put back or changed: whether Command+Z's window ends there. Only a word picked
    /// in the menu under a fix (`pickedID`, no Command+Z behind it) is the user's own edit and hands
    /// Command+Z back to the app. A Command+Z (`commandZ`, its window) keeps it, also when it picked
    /// the newest fix in reach after typing on: Hunch's change reopened the window, so the next
    /// Command+Z steps back to the fix before (review 5 U1). `pickedID` is the id the revert was
    /// asked for, never the one Command+Z resolved.
    public static func endsAfterRevert(pickedID: Int?, commandZ: CommandZWindow?) -> Bool {
        commandZ == nil && pickedID != nil
    }

    /// Text added at the end from `last` to `before` (read windows that start later tolerated), nil
    /// when anything else changed.
    static func appended(from last: String, to before: String) -> String? {
        let a = norm(last), b = norm(before)
        if b.count > a.count, b.hasPrefix(a) { return String(b.dropFirst(a.count)) }
        for shift in 1...16 where a.count > shift {
            let kept = a.dropFirst(shift)
            if b.count > kept.count, b.hasPrefix(kept) { return String(b.dropFirst(kept.count)) }
        }
        return nil
    }

    static func norm(_ s: String) -> String { CatchUpPlan.norm(s) }
}
