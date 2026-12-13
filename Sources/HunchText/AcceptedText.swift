import Foundation

/// A suggestion just taken: its words are the model's, so autocorrect leaves them alone, but words the
/// user types right after it are looked at as usual (the user, 2026-12-11: ". i " typed straight after
/// taking a suggestion was never capitalized).
public enum AcceptedText {
    /// How many characters at the start of `before` are the text up to and including the taken
    /// suggestion (`accepted`: the before-caret text right after it went in). nil once `before` no
    /// longer starts with it (deleted, edited, another field's text). A Chromium field's no-break
    /// spaces count as spaces.
    public static func prefixCount(before: String, accepted: String) -> Int? {
        guard !accepted.isEmpty, before.count >= accepted.count else { return nil }
        let norm = { (s: Substring) in s.replacingOccurrences(of: "\u{00A0}", with: " ") }
        guard norm(before.prefix(accepted.count)) == norm(Substring(accepted)) else { return nil }
        return accepted.count
    }

    /// The user has typed a word of their own after the taken suggestion (a letter or digit after it).
    public static func typedAfter(before: String, accepted: String) -> Bool {
        guard let n = prefixCount(before: before, accepted: accepted) else { return false }
        return before.dropFirst(n).contains { $0.isLetter || $0.isNumber }
    }
}
