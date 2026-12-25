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

    /// The live words with chunked cleanup (`DictationChunkLedger`): the settled chunks' cleaned text,
    /// the chunk at the model (Whisper's text), then the rest of Whisper's text and the rough words.
    /// `final`: the user stopped, and the final pass redoes the last settled chunk (`redo`) and the rest.
    public static func chunked(speaking: Int, whisper: [Int: String], rough: [Int: String],
                               ledger: DictationChunkLedger, final: Bool = false) -> Parts {
        let base = Self.preview(speaking: speaking, whisper: whisper, rough: rough)
        var phrases: [String] = []
        while let text = whisper[phrases.count] { phrases.append(text) }
        var parts = Parts()
        let settled = ledger.settledTexts
        if final, let last = settled.last {
            parts.settled = DictationChunks.join(Array(settled.dropLast()))
            parts.redo = last
        } else {
            parts.settled = DictationChunks.join(settled)
        }
        parts.cleaning = ledger.inFlight?.raw ?? ""
        let end = DictationChunks.Place(phrases.count)
        parts.heard = ledger.next < end ? DictationChunks.text(phrases: phrases, ledger.next..<end) : ""
        parts.rough = base.rough
        return parts
    }

    /// The pieces of chunked live words, in reading order (`chunked`).
    public struct Parts: Sendable, Equatable {
        public var settled = ""
        public var redo = ""
        public var cleaning = ""
        public var heard = ""
        public var rough = ""

        public init(settled: String = "", redo: String = "", cleaning: String = "", heard: String = "",
                    rough: String = "") {
            self.settled = settled
            self.redo = redo
            self.cleaning = cleaning
            self.heard = heard
            self.rough = rough
        }

        public var isEmpty: Bool { [settled, redo, cleaning, heard, rough].allSatisfy(\.isEmpty) }
        /// All of it as one line (the ghost).
        public var all: String { joined([settled, redo, cleaning, heard, rough]) }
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

    /// `parts`, trimmed, one space between each (none between Chinese or Japanese), empty ones left out.
    public static func joined(_ parts: [String]) -> String {
        DictationChunks.join(parts)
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
