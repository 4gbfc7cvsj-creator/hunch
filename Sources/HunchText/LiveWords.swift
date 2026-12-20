import Foundation

/// What live dictation shows while the user speaks (Settings → Dictation → live words): Whisper's
/// text for the phrases it has finished, then the recognizer's rough words for the phrases after them.
/// It's drawn like a suggestion, right after the caret, while it fits on the caret's line; after that
/// in Hunch's own box above the text box, with the field's text in front of it. The field itself is
/// left alone until the cleaned text goes in, in one paste.
public enum LiveWords {
    /// `speaking`: the number of the phrase being spoken now (phrases before it are finished and wait
    /// for Whisper, which works through them in order). `whisper` and `rough` are keyed by phrase
    /// number; an empty Whisper text is a phrase with nothing said.
    public static func preview(speaking: Int, whisper: [Int: String], rough: [Int: String]) -> Preview {
        var heard: [String] = []
        var index = 0
        while index <= max(0, speaking), let text = whisper[index] {
            heard.append(text)
            index += 1
        }
        var pending: [String] = []
        while index <= max(0, speaking) {
            if let text = rough[index] { pending.append(text) }
            index += 1
        }
        return Preview(heard: joined(heard), rough: joined(pending))
    }

    public struct Preview: Sendable, Equatable {
        /// Whisper's text so far.
        public var heard: String
        /// Rough words after it, not yet replaced by Whisper's.
        public var rough: String

        public init(heard: String, rough: String) {
            self.heard = heard
            self.rough = rough
        }

        public var isEmpty: Bool { heard.isEmpty && rough.isEmpty }
    }

    /// `parts`, trimmed, one space between each, empty ones left out.
    public static func joined(_ parts: [String]) -> String {
        parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// The live words drawn after the caret as a continuation of `before` (the field's text up to the
    /// caret): one space in front, unless `before` is empty or ends in whitespace, or the words start
    /// with punctuation that hugs the word before it.
    public static func continuation(_ text: String, after before: String) -> String {
        guard let first = text.first, let last = before.last, !last.isWhitespace,
              !first.isWhitespace, !",.!?;:".contains(first) else { return text }
        return " " + text
    }

    /// The box's text: the field's text before the caret, then Whisper's, then the rough words, one
    /// space between each, empty parts left out.
    public static func boxText(typed: String, heard: String, rough: String) -> String {
        joined([typed, heard, rough])
    }
}
