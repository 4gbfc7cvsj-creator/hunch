import Foundation

/// A Strong reread's changes as they go into the field (`AutocorrectFollowUp.applyPass`): one edit at
/// the caret that deletes back to the first change still applicable and types the corrected stretch,
/// the way automatic fixes go in. Then each change is recorded on its own (`steps`) for its underline,
/// and Backspace may take back the change at the caret (`backspaceUndo`).
///
/// Pure: the app reads the field, checks the plan, types, and records what the plan says.
public struct PassPlan: Sendable, Equatable {
    /// Why a pass, or putting one back, does nothing.
    public enum Skip: String, Error, Sendable, Equatable {
        /// The field changed under every change (or, putting a pass back, under the pass).
        case fieldChanged
        /// The stretch from the first change to the caret is longer than `maxStretch`.
        case stretchTooLong
        /// A line break was typed since the pass (Return during it): retyping back through it would
        /// undo the new line, and in a list a new item. That paragraph is the writer's next one.
        case lineBreak
        /// The changes cancel out (one undoes another): nothing to put in, and putting it in anyway
        /// would repeat at every pause.
        case noChange
        /// Putting a pass back: more than `maxRevertTail` typed since, or a line break.
        case tooMuchTyped
    }

    /// Longest stretch, from the first change to the caret, that a pass retypes.
    public static let maxStretch = 400
    /// Longest text typed after a pass that putting the pass back retypes.
    public static let maxRevertTail = 300

    /// The text before the caret the plan was made on.
    public var before: String
    /// The changes still applicable there, in order.
    public var changes: [OwnFixEdit]
    /// Text before the first change, the stretch from it to the caret as typed, and as the pass leaves it.
    public var head: String
    public var old: String
    public var new: String
    /// `before` once the pass is in (`head + new`).
    public var after: String

    public var edits: [RewriteEdit] { changes.map(\.edit) }

    /// The plan for `passEdits`, made on `original`, now that the field reads `fresh` before the caret.
    public static func make(_ passEdits: [OwnFixEdit], original: String, fresh: String) -> Result<PassPlan, Skip> {
        let still = FieldRewrite.stillApplicable(passEdits.map(\.edit), original: original, fresh: fresh)
        let changes = passEdits.filter { still.contains($0.edit) }
        let edits = changes.map(\.edit)
        guard let first = edits.first else { return .failure(.fieldChanged) }
        let units = Array(fresh.utf16)
        let head = String(decoding: units[..<first.range.lowerBound], as: UTF16.self)
        let old = String(decoding: units[first.range.lowerBound...], as: UTF16.self)
        guard old.count <= maxStretch else { return .failure(.stretchTooLong) }
        guard !old.contains(where: \.isNewline) else { return .failure(.lineBreak) }
        let after = FieldRewrite.apply(edits, to: fresh)
        guard after != fresh else { return .failure(.noChange) }
        let new = String(after.dropFirst(head.count))
        return .success(PassPlan(before: fresh, changes: changes, head: head, old: old, new: new, after: after))
    }

    // MARK: Recording each change

    /// What the fix history hears for one change, in order, on the text as it was then.
    public struct Step: Sendable, Equatable {
        public enum Entry: Sendable, Equatable {
            /// A new entry, with its own underline (automatic). `typed`: what undo puts back, when it
            /// isn't `original` (the change replaced Hunch's own fix).
            case record(beforeFix: String, original: String, replacement: String, tail: String, typed: String?)
            /// The change takes back Hunch's own fix: no underline; the other entries follow the change.
            case takeBack(from: String, to: String)
        }
        /// Entries of Hunch's own fixes this change replaces: they leave first.
        public var removes: [Int]
        /// nil: nothing to record (an added or dropped word with no word to join).
        public var entry: Entry?

        public init(removes: [Int], entry: Entry?) {
            self.removes = removes
            self.entry = entry
        }
    }

    /// Each change's step, left to right, each on the text the changes before it left.
    public var steps: [Step] {
        var state = before
        var shift = 0
        var out: [Step] = []
        for change in changes {
            let e = change.edit
            var moved = change
            moved.edit.range = (e.range.lowerBound + shift)..<(e.range.upperBound + shift)
            shift += e.replacement.utf16.count - e.range.count
            let next = FieldRewrite.apply([moved.edit], to: state)
            var entry: Step.Entry?
            if change.revertsFix {
                let at = moved.edit.range.lowerBound
                entry = .takeBack(from: String(decoding: Array(state.utf16)[at...], as: UTF16.self),
                                  to: String(decoding: Array(next.utf16)[at...], as: UTF16.self))
            } else if let (r, typed) = moved.recordable(in: state) {
                let tail = String(decoding: Array(state.utf16)[r.range.upperBound...], as: UTF16.self)
                entry = .record(beforeFix: state, original: r.original, replacement: r.replacement, tail: tail,
                                typed: change.typed == nil ? nil : typed)
            }
            out.append(Step(removes: change.replacesFixes, entry: entry))
            state = next
        }
        return out
    }

    // MARK: The mark under each change

    /// A changed word once the pass is in: UTF-16 units back from the caret to its start, and its length.
    public struct Span: Sendable, Equatable {
        public var back: Int
        public var length: Int

        public init(back: Int, length: Int) {
            self.back = back
            self.length = length
        }
    }

    /// Each change's new text once the pass is in, left to right, counted back from the end of `after`
    /// (where the caret is): the words the pass changed get a mark, not the whole retyped stretch.
    /// Spaces at either end are left out; a change that leaves no text (a dropped word) has none.
    public var changedSpans: [Span] {
        let total = after.utf16.count
        var shift = 0
        var out: [Span] = []
        for e in edits.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
            let start = e.range.lowerBound + shift
            shift += e.replacement.utf16.count - e.range.count
            let units = Array(e.replacement.utf16)
            let isSpace: (UInt16) -> Bool = { $0 == 0x20 || $0 == 0x09 || $0 == 0xA0 }
            guard let first = units.firstIndex(where: { !isSpace($0) }),
                  let last = units.lastIndex(where: { !isSpace($0) }) else { continue }
            out.append(Span(back: total - (start + first), length: last - first + 1))
        }
        return out
    }

    // MARK: Backspace right after

    /// What `AutoFixUndo.applied` is given so that Backspace takes back a change.
    public struct UndoStage: Sendable, Equatable {
        public var beforeFix: String
        public var original: String
        public var fix: String
        public var trailing: String

        public init(beforeFix: String, original: String, fix: String, trailing: String) {
            self.beforeFix = beforeFix
            self.original = original
            self.fix = fix
            self.trailing = trailing
        }
    }

    public enum BackspaceUndo: Sendable, Equatable {
        /// The last change isn't in the word at the caret: Backspace stays a delete.
        case notAtCaret
        /// Several changes: Backspace takes back the one at the caret alone (the others stay for
        /// Command+Z or the menu under each).
        case nearestOnly(UndoStage)
        /// One change: Backspace takes back the whole stretch.
        case whole(UndoStage)
        /// At the caret, but the stretch can't be split for an undo.
        case unavailable
    }

    /// Backspace takes back only a change in the word at the caret: with more than one change, that
    /// one alone; a change further back, none.
    public var backspaceUndo: BackspaceUndo {
        let edits = self.edits
        guard let nearest = edits.max(by: { $0.range.lowerBound < $1.range.lowerBound }) else { return .unavailable }
        let units = Array(before.utf16)
        guard FixHistory<Int>.fixAtCaret(textAfterFix: String(decoding: units[nearest.range.upperBound...],
                                                               as: UTF16.self)) else { return .notAtCaret }
        if edits.count > 1 {
            let partial = String(FieldRewrite.apply(edits.filter { $0 != nearest }, to: before).dropFirst(head.count))
            guard let s = SingleWordChange.staged(old: old, partial: partial, new: new) else { return .unavailable }
            return .nearestOnly(UndoStage(beforeFix: head + s.partial + s.trailing, original: s.partial, fix: s.new,
                                          trailing: s.trailing))
        }
        guard let stretch = SingleWordChange.split(old: old, new: new, wholeStretch: true) else { return .unavailable }
        return .whole(UndoStage(beforeFix: before, original: stretch.original, fix: stretch.fix,
                                trailing: stretch.trailing))
    }

    // MARK: Putting a pass back

    /// What was typed after a pass that left `head + new` before the caret, now that the field reads
    /// `before`: putting the pass back retypes `old` and it.
    public static func revertTail(before: String, head: String, new: String) -> Result<String, Skip> {
        guard before.hasPrefix(head + new) else { return .failure(.fieldChanged) }
        let tail = String(before.dropFirst(head.count + new.count))
        guard tail.count <= maxRevertTail, !tail.contains(where: \.isNewline) else { return .failure(.tooMuchTyped) }
        return .success(tail)
    }
}
