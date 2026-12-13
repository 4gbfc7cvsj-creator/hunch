import Foundation

/// After a "delete back, then type" edit at the caret was refused partway (focus or Secure Input
/// changed, a key event couldn't be posted): what puts the text back as it was, so a fix, undo or
/// reread that failed never leaves a word deleted. Pure.
public enum TailReplaceRecovery {
    /// `original`: the text before the caret before the edit. The edit deleted its last `deleted`
    /// characters and was to type `typed`. `now`: the text before the caret read after the failure.
    /// Returns the Backspaces and text that restore `original`, or nil when nothing was lost (the
    /// field shows `original`, or the whole edit went in) or the field changed some other way (the
    /// user typed, the caret moved): then nothing is touched.
    public static func restore(original: String, deleted: String, typed: String,
                               now: String) -> (deleteCount: Int, text: String)? {
        guard original.hasSuffix(deleted), now != original else { return nil }
        let base = String(original.dropLast(deleted.count))
        if now == base + typed { return nil }
        // Only some of the Backspaces went through: type the rest of the deleted text back.
        if now.count >= base.count, original.hasPrefix(now) {
            return (0, String(original.dropFirst(now.count)))
        }
        // All deleted, part (or none) of the new text typed: take that part out, then the old text.
        if now.hasPrefix(base) {
            let extra = String(now.dropFirst(base.count))
            guard typed.hasPrefix(extra) else { return nil }
            return (extra.count, deleted)
        }
        return nil
    }
}
