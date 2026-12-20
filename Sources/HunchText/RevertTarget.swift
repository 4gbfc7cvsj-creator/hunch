import Foundation

// Which fix a revert puts back (`AutocorrectFollowUp.revert`): Command+Z's window checked against the
// read the undo works from, the fix asked for (or the newest) found in the field, and the plan that
// puts the word as typed, or another word, in its place.

extension CommandZWindow {
    /// What Command+Z puts back, checked against the read the undo works from (`before`, `after`).
    /// Typed on since Hunch's change: `history` follows the read first, since the keys typed after
    /// the fix may not have been read yet.
    public func target<Field: Hashable & Sendable>(reading before: String, after: String, selectionLength: Int,
                                                   history: inout FixHistory<Field>, field: Field) -> Target {
        var window = self
        window.read(before: before, selectionLength: selectionLength)
        if window.typedOn { history.update(field: field, before: before, after: after) }
        return window.target(newest: history.entries.last, before: before)
    }
}

/// The fix a revert works on, the text it was found in, and how far the caret was moved back from
/// there over unchanged text (UTF-16 units; 0: at the end).
public struct RevertCandidate: Sendable, Equatable {
    public var fix: RecordedFix
    public var home: String
    public var caretBack: Int

    public init(fix: RecordedFix, home: String, caretBack: Int) {
        self.fix = fix
        self.home = home
        self.caretBack = caretBack
    }
}

/// Why a revert does nothing.
public enum RevertMiss: String, Error, Sendable, Equatable {
    /// The field isn't the text the fixes were found in, with at most the caret moved back.
    case fieldChanged
    /// No fix asked for (or none at all) still matches the field.
    case nothingMatches
    /// The word picked in the menu is the fix itself.
    case fixItselfPicked
    /// The text around the fix changed: the fix can't be put back any more.
    case textAroundChanged
}

extension FixHistory {
    /// The fix `id` (nil: the newest still in the field) as the read `before`/`after` finds it. A fix
    /// whose menu is open (`menuSnapshot`, this field's) is found in the text it was found in then, if
    /// the host reported a change meanwhile.
    public func revertCandidate(field: Field, id: Int?, before: String, after: String,
                                menuSnapshot: (fix: RecordedFix, home: String)?) -> Result<RevertCandidate, RevertMiss> {
        var home = self.home
        var candidates = home.map { matching(field: field, before: $0) } ?? []
        if let id, !candidates.contains(where: { $0.id == id }), let snap = menuSnapshot, snap.fix.id == id {
            home = snap.home
            candidates = [snap.fix]
        }
        guard let home, let back = Self.caretBack(home: home, before: before, after: after) else {
            return .failure(.fieldChanged)
        }
        guard let fix = id.map({ id in candidates.first { $0.id == id } }) ?? candidates.first else {
            return .failure(.nothingMatches)
        }
        return .success(RevertCandidate(fix: fix, home: home, caretBack: back))
    }

    /// The plan that puts `word` (nil: the word as typed) in `fix`'s place, the caret at the end of
    /// `before`.
    public static func revertStep(_ fix: RecordedFix, before: String, to word: String?) -> Result<CatchUpPlan, RevertMiss> {
        let target = word ?? fix.original
        guard target != fix.replacement else { return .failure(.fixItselfPicked) }
        guard let plan = revertPlan(fix, before: before, to: target) else { return .failure(.textAroundChanged) }
        return .success(plan)
    }
}
