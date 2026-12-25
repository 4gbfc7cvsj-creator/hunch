import Foundation

/// The caret moved back over unchanged text (an arrow key, a click into the text), told from two
/// reads of the field. A read holds only part of a long field (`ContextLimits`: 4000 characters before
/// the caret, 400 after it), so a caret far back shows only the start of the text it moved over, and
/// its text before the caret starts further back than `home` does. Pure.
public enum CaretMove {
    /// Text after the caret at least this long may be cut off by the read's window.
    static let cutAfter = 300
    /// Text before the caret at least this long may be cut off by the read's window.
    static let cutBefore = 3000

    /// The text between the caret in the read `before`/`after` and the end of `home` (where the caret
    /// was): empty when it is there, nil when the read isn't `home` with the caret moved back.
    public static func text(home: String, before: String, after: String) -> Substring? {
        if home == before { return "" }
        if home.hasPrefix(before) {
            let moved = home.dropFirst(before.count)
            return follows(moved, in: after) ? moved : nil
        }
        guard before.count >= cutBefore, home.count >= cutBefore else { return nil }
        // A fix of Hunch's own made the text longer, so the window now starts a little further on:
        // `before`'s start is inside `home` (which is the last read with the fix in it).
        if let found = home.range(of: before.prefix(64)), home[found.lowerBound...].hasPrefix(before) {
            let moved = home[found.lowerBound...].dropFirst(before.count)
            if follows(moved, in: after) { return moved }
        }
        // Both start at the window's edge: `home`'s start is somewhere inside `before`.
        let start = home.prefix(64)
        var from = before.startIndex
        while let found = before.range(of: start, range: from..<before.endIndex) {
            let shared = before[found.lowerBound...]
            if home.hasPrefix(shared) {
                let moved = home.dropFirst(shared.count)
                if follows(moved, in: after) { return moved }
            }
            from = before.index(after: found.lowerBound)
        }
        return nil
    }

    /// `after` with what the read's window cut off put back from `old`, the field's text at the last read
    /// (unchanged there): an edit far back in a long text then reads as that edit alone. `caret`:
    /// characters before the caret now; where `after` occurs more than once in `old`, the nearest counts.
    static func completed(after: String, from old: String, caret: Int) -> String {
        guard after.count >= cutAfter else { return after }
        var best: (end: String.Index, distance: Int)?
        var from = old.startIndex
        while let found = old.range(of: after, range: from..<old.endIndex) {
            let distance = abs(old.distance(from: old.startIndex, to: found.lowerBound) - caret)
            if let b = best, b.distance <= distance { break }
            best = (found.upperBound, distance)
            from = old.index(after: found.lowerBound)
        }
        return best.map { after + old[$0.end...] } ?? after
    }

    private static func follows(_ moved: Substring, in after: String) -> Bool {
        after.hasPrefix(moved) || (after.count >= cutAfter && moved.hasPrefix(after))
    }
}

/// Whether a read may start Strong's reread: only typing does. Coming into a field starts none (its text
/// may be an old note), a click or an arrow key that puts the
/// caret elsewhere in unchanged text neither, and neither does a caret inside a word (what stands
/// before it is not what was written: "the a|ddress"). Pure.
public struct RereadGate: Sendable {
    private var last: (before: String, after: String)?
    /// The newest change was no typing.
    private var moved = true

    public init() {}

    /// `sameField` false: another field than the last read's.
    public mutating func allows(before: String, after: String, sameField: Bool) -> Bool {
        // Some hosts give the field a new identity while it is typed in: text that goes on is the same field.
        if !sameField, !(last.map { !$0.before.isEmpty && before.hasPrefix($0.before) && after == $0.after } ?? false) {
            last = nil
        }
        if let last {
            if last.before != before || last.after != after { moved = Self.isMove(from: last, to: (before, after)) }
        } else {
            moved = true
        }
        last = (before, after)
        return !moved && !Self.insideWord(before: before, after: after)
    }

    static func insideWord(before: String, after: String) -> Bool {
        guard let b = before.last, let a = after.first else { return false }
        return (b.isLetter || b.isNumber) && (a.isLetter || a.isNumber)
    }

    /// The text is the same with the caret elsewhere. Typing leaves the text after the caret alone.
    private static func isMove(from old: (before: String, after: String), to new: (before: String, after: String)) -> Bool {
        guard old.before != new.before, old.after != new.after else { return false }
        return CaretMove.text(home: old.before, before: new.before, after: new.after) != nil
            || CaretMove.text(home: new.before, before: old.before, after: old.after) != nil
    }
}
