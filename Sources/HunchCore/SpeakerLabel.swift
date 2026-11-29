import Foundation

/// Speaker labels ("Me:", "Them:", a sender's name and a colon) in model output. The screen text
/// marks who wrote each chat line that way (`ChatSides` in HunchScreen), and a small model copies
/// the format: a reply came back as "Me: The app sends learned…", and a completion went on with
/// "one? Me: Yes, it's a new suite." Nobody types those labels into a message box.
public enum SpeakerLabel {
    /// The labels the screen pipeline writes for the two sides (`ChatSides.meLabel` / `themLabel`).
    public static let sideLabels: Set<String> = ["Me", "Them"]

    /// Sender names used as labels in the screen text: "Alex: …" at a line start, at most 30
    /// characters, no digits, starting uppercase, seen on at least two lines (one "Note: …" line in a
    /// document is not a chat label) or on one line of a screen that also has "Me:"/"Them:" lines.
    /// The side labels always count.
    public static func labels(inScreen screen: String?) -> Set<String> {
        var counts: [String: Int] = [:]
        for line in (screen ?? "").split(separator: "\n") {
            guard let label = lineLabel(line) else { continue }
            counts[label, default: 0] += 1
        }
        // With a "Me:" or "Them:" line on screen it is a labeled chat: one line is enough for a name.
        let chat = counts.keys.contains { sideLabels.contains($0) }
        let names = counts.filter { chat || $0.value >= 2 }.map(\.key)
        return sideLabels.union(names)
    }

    /// The label a screen line starts with, if it has one shaped like a speaker label.
    public static func lineLabel(_ line: Substring) -> String? {
        guard let colon = line.firstIndex(where: { $0 == ":" || $0 == "：" }) else { return nil }
        let label = line[..<colon].trimmingCharacters(in: .whitespaces)
        let rest = line[line.index(after: colon)...]
        guard !label.isEmpty, label.count <= 30, label.first?.isUppercase == true,
              !label.contains(where: { $0.isNumber || ".•·-*#/\\[]()<>\"'".contains($0) }),
              label.split(separator: " ").count <= 3,
              rest.first.map({ $0 == " " || $0 == "\u{3000}" }) ?? false else { return nil }
        return label
    }

    /// `text` without a leading speaker label: "Me: Sounds good" → "Sounds good". Unchanged when it
    /// starts with anything else, or when the label is all there is.
    public static func stripLeading(_ text: String, labels: Set<String> = sideLabels) -> String {
        guard let end = labelEnd(in: Substring(text), labels: labels) else { return text }
        let rest = text[end...].trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? text : rest
    }

    /// Where a completion turns into the next chat line: the index of the first speaker label after
    /// the start ("one? Me: Yes" → the index of "Me"). Nil when there is none. A label counts only
    /// after a space or line break, not inside a word ("Theme: …" has none).
    public static func nextTurnStart(in text: String, labels: Set<String> = sideLabels) -> String.Index? {
        var i = text.startIndex
        while i < text.endIndex {
            if i != text.startIndex, text[text.index(before: i)].isWhitespace,
               labelEnd(in: text[i...], labels: labels) != nil {
                return i
            }
            i = text.index(after: i)
        }
        return nil
    }

    /// End of a label at the very start of `text` (just past the colon), or nil.
    static func labelEnd(in text: Substring, labels: Set<String>) -> String.Index? {
        for label in labels where text.hasPrefix(label) {
            var j = text.index(text.startIndex, offsetBy: label.count)
            while j < text.endIndex, text[j] == " " { j = text.index(after: j) }
            guard j < text.endIndex, text[j] == ":" || text[j] == "：" else { continue }
            let after = text.index(after: j)
            // "Me:" then a space (or the end): "Me:30" is not a label.
            if after == text.endIndex || text[after].isWhitespace { return after }
        }
        return nil
    }
}
