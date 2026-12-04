import Foundation

/// The Tone and Notes boxes in Settings → Apps keep their own draft, apart from the saved value, so that
/// clearing a box doesn't refill it while typing. When the saved value changes under the box (Restore built-in
/// settings, Reset to built-in behavior), the draft must follow it, or the next keystroke saves the old text
/// back (code-review-3 P1-2).
public enum InstructionsDraft {
    /// The text the box should show now that the saved value is `own` (nil: follows `inherited`), or nil to keep
    /// the draft as it is. A draft that already stands for the saved value is kept: each keystroke saves, and an
    /// empty draft or one equal to the inherited text saves as nil.
    public static func resync(draft: String, own: String?, inherited: String?) -> String? {
        let typed = trimmed(draft)
        if let own {
            return typed == trimmed(own) ? nil : own
        }
        let follows = trimmed(inherited ?? "")
        if typed.isEmpty || (!follows.isEmpty && typed == follows) { return nil }
        return inherited ?? ""
    }

    private static func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
}
