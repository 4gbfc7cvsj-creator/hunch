import Foundation

/// A finished suggestion on its way to the ghost (`SuggestionCoordinator.startRequest`): the user's
/// own chat shorthand swapped in, and whether the ghost then shows it.
public enum ResultShaping {
    /// The suggestion starts inside the word being typed: that word is the user's, never swapped.
    public static func continuesWord(before: String) -> Bool {
        before.last.map { $0.isLetter || $0.isNumber } ?? false
    }

    /// The text to show for a result that has one (`shown`), with the user's shorthand swapped in.
    public static func finalText(_ shown: String?, profile: ShorthandProfile,
                                 continuesWord: Bool) -> (text: String?, swaps: [ShorthandSwap.Swap]) {
        guard let raw = shown, !profile.isEmpty else { return (shown, []) }
        let swapped = ShorthandSwap.apply(raw, profile: profile, continuesWord: continuesWord)
        return (swapped.text, swapped.swaps)
    }

    /// The ghost shows the result: its remaining text is the end of `text` (a late result shows
    /// only the part not typed yet).
    public static func displayed(_ text: String?, ghostRemaining remaining: String?) -> Bool {
        guard let text, let remaining, !remaining.isEmpty else { return false }
        return text.hasSuffix(remaining)
    }
}
