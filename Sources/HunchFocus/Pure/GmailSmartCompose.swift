import Foundation

/// Gmail's Smart Compose draws its suggestion as gray text after the caret with a "tab" chip, and
/// both sit in the message body as a non-editable span, so Accessibility reports them as text after
/// the caret (live 2026-12-02: after = " questions\ntab\n--\n…"). Read as is, the caret looks
/// mid-line and the gray words become context. This finds that stretch so the reader can drop it.
public enum GmailSmartCompose {
    public static let host = "mail.google.com"

    /// The chip's label as Gmail draws it (its own line after the gray words).
    static let chipLabels: Set<String> = ["tab", "Tab", "TAB"]

    /// How many characters at the start of `after` are Smart Compose's suggestion and chip
    /// (through the line break after the chip, or the end), or nil when there is none: on
    /// mail.google.com, a line of at most a sentence that doesn't start with a line break, then a
    /// line holding only the chip's label.
    public static func leakedLength(after: String, host: String?) -> Int? {
        guard host == Self.host, let first = after.first, !first.isNewline else { return nil }
        let lines = after.split(separator: "\n", maxSplits: 2, omittingEmptySubsequences: false)
        guard lines.count >= 2, lines[0].count <= 120, chipLabels.contains(String(lines[1])) else { return nil }
        // The gray words, their line break, the chip, and the chip's line break when there is one.
        return lines[0].count + 1 + lines[1].count + (lines.count > 2 ? 1 : 0)
    }
}
