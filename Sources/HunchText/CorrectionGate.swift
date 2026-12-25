import Foundation

/// Whether the words before the caret are looked at for spelling fixes on this read
/// (`SuggestionCoordinator.showCorrectionIfMisspelled`), and which findings a field's dismissed
/// words leave out.
public enum CorrectionGate {
    /// Right after a suggestion was taken its words are the model's: nothing is looked at this long,
    /// unless the user has typed a word of their own after it.
    public static let acceptQuiet: Duration = .seconds(2)

    public struct Words: Sendable, Equatable {
        /// The words just typed are looked at (a fix shown, or settled by Fix automatically).
        public var looked: Bool
        /// Characters at the start of the text that are a suggestion just taken: Fix automatically
        /// leaves its words alone (`AcceptedText.prefixCount`).
        public var settledThrough: Int?

        public init(looked: Bool, settledThrough: Int?) {
            self.looked = looked
            self.settledThrough = settledThrough
        }
    }

    /// - `acceptedBefore`: the text before the caret right after a suggestion was taken in this field.
    /// - `sinceAccept`: time since a suggestion was last taken (any field; nil: none yet).
    /// - `caretPlaced`: the caret's place is known (`GeometryQuality.derived` or better).
    /// - `emojiDismissedHere`: an emoji ghost was dismissed at exactly this text.
    /// - `holdingAccept`: a fast-Tab hold is active.
    public static func words(before: String, caretAtLineEnd: Bool, caretPlaced: Bool, acceptedBefore: String?,
                             sinceAccept: Duration?, emojiDismissedHere: Bool, holdingAccept: Bool) -> Words {
        let settledThrough = acceptedBefore.flatMap { AcceptedText.prefixCount(before: before, accepted: $0) }
        let typedAfterAccept = acceptedBefore.map { AcceptedText.typedAfter(before: before, accepted: $0) } ?? false
        let justAccepted = (sinceAccept.map { $0 < acceptQuiet } ?? false) && !typedAfterAccept
        let looked = caretPlaced && caretAtLineEnd && !emojiDismissedHere && !justAccepted && !holdingAccept
        return Words(looked: looked, settledThrough: settledThrough)
    }

    /// True when `word` was dismissed with Escape in the field (`dismissed` holds lowercased words).
    public static func isDismissed(_ word: String, dismissed: Set<String>) -> Bool {
        dismissed.contains(word.lowercased())
    }

    /// Fix automatically: what the finder makes of a word, leaving out words dismissed in the field.
    public static func sparing(_ finding: CorrectionFinding?, dismissed: Set<String>) -> CorrectionFinding? {
        switch finding {
        case .fix(let p)? where isDismissed(p.misspelled, dismissed: dismissed): nil
        case .ambiguous(let t)? where isDismissed(t.misspelled, dismissed: dismissed): nil
        case let found: found
        }
    }

    /// `finding` without a fix that `waits` for Strong's reread (typed word, fix). A waiting typo stays: the
    /// model's pick is checked once it's made. One in quotes stays too: it is only underlined.
    public static func leavingForReread(_ finding: CorrectionFinding?, waits: (String, String) -> Bool) -> CorrectionFinding? {
        if case .fix(let p)? = finding, !p.quoted, waits(p.misspelled, p.replacement) { return nil }
        return finding
    }
}
