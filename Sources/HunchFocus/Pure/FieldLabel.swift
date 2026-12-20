import Foundation

/// Joins a field's `AXTitle` and `AXDescription` into one label. Chromium-based apps (Slack, the
/// Claude desktop app) put the same aria-label in both, so a plain join read "Message to x Message
/// to x". The same text, or one that already holds the other, is kept once.
public enum FieldLabel {
    public static func combine(_ title: String?, _ description: String?) -> String? {
        let parts = [title, description].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let first = parts.first else { return nil }
        guard parts.count == 2 else { return first }
        let second = parts[1]
        let a = normalized(first), b = normalized(second)
        if a == b || a.contains(b) { return first }
        if b.contains(a) { return second }
        return first + " " + second
    }

    private static func normalized(_ s: String) -> String {
        s.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
