import Foundation

// Words Hunch would change but hasn't (`docs/features/autocorrect-underline.md`): kept in a `FixHistory`
// of their own, so they follow typing, edits and Hunch's own changes the way fixes that went in do.

/// A word found wrong and left as typed: what it could be, and the text after it up to the caret.
public struct OpenFix: Sendable, Equatable {
    public var word: String
    /// Likeliest first.
    public var guesses: [String]
    public var tail: String

    public init(word: String, guesses: [String], tail: String) {
        self.word = word
        self.guesses = guesses
        self.tail = tail
    }
}

extension FixHistory {
    /// Most guesses offered for a word.
    public static var maxGuesses: Int { 3 }

    /// Ids of open words start here, so they never meet a fix's.
    public static var firstOpenID: Int { 1_000_000 }

    /// The list of open words: more of them than fixes, since nothing takes them off but the user.
    public static func openWords() -> FixHistory { FixHistory(firstID: firstOpenID, limit: 20) }

    /// Notes `open`, found in the text `before` the caret (the user may have typed on since). A word
    /// already noted in the same place keeps its id, with the new guesses first; one that overlaps others
    /// takes their place. Returns the entry's id, nil when there is nothing to offer or no place for it.
    @discardableResult
    public mutating func mark(field: Field, before: String, _ open: OpenFix) -> Int? {
        var word = open.word, tail = open.tail
        var guesses = open.guesses.filter { !$0.isEmpty }
        // Only spaces or marks are wrong ("hello ,"): the line goes under the word before too.
        if !word.contains(where: \.isLetter), before.hasSuffix(word + tail) {
            let head = before.dropLast(word.count + tail.count)
            let lead = String(head.reversed().prefix { !$0.isWhitespace }.reversed())
            word = lead + word
            guesses = guesses.map { lead + $0 }
        }
        // The space or mark after the word that every guess keeps isn't part of what is wrong.
        while let c = word.last, !Self.isWordCharacter(c), word.count > 1, !guesses.isEmpty,
              guesses.allSatisfy({ $0.last == c && $0.count > 1 }) {
            word.removeLast()
            guesses = guesses.map { String($0.dropLast()) }
            tail = String(c) + tail
        }
        guesses = Self.distinct(guesses, besides: word)
        guard !guesses.isEmpty, word.contains(where: \.isLetter), !word.contains(where: \.isNewline),
              before.hasSuffix(word + tail) else { return nil }
        guard let typedOn = follow(field: field, to: before) else { return nil }
        let span = word + tail + typedOn
        guard span.count - word.count <= Self.maxTail else { return nil }
        let head = before.dropLast(word.count + tail.count)
        let far = span.count, near = span.count - word.count
        if let same = entries.first(where: { $0.span == span && $0.replacement == word }) {
            return offer(id: same.id, guesses: Self.distinct(guesses + same.guesses, besides: word))
        }
        entries.removeAll { $0.span.count > near && $0.span.count - $0.replacement.count < far }
        return insertOpen(word: word, span: span, anchor: String(head.suffix(Self.anchorLength)), guesses: guesses)
    }

    /// Whether an entry covers any of the `length` characters that start `back` characters before the end.
    public func covers(back: Int, length: Int) -> Bool {
        entries.contains { $0.span.count > back - length && $0.span.count - $0.replacement.count < back }
    }

    /// The guesses close enough to `typed` to be what was meant: autocorrect offers corrections, not other
    /// words that would fit the sentence ("instead" for "definately"). Longer words get more room;
    /// apostrophes, spaces and capitals don't count. `slack`: that many more changed letters.
    public static func near(_ guesses: [String], to typed: String, slack: Int = 0) -> [String] {
        func plain(_ s: String) -> String { String(s.lowercased().filter { $0.isLetter || $0.isNumber }) }
        let word = plain(typed)
        let most = switch word.count {
        case ...6: 1
        case ...9: 2
        default: 3
        }
        return guesses.filter { EditDistance.osa(word, plain($0)) <= most + slack }
    }

    static func distinct(_ guesses: [String], besides word: String) -> [String] {
        var out: [String] = []
        for g in guesses where g != word && !out.contains(g) { out.append(g) }
        return Array(out.prefix(maxGuesses))
    }

    /// The characters from the caret in the read `before`/`after` to the end of `fix`'s word: positive to
    /// the right, negative to the left. Nil when the read isn't `home` with the caret moved back.
    public static func stepsToWordEnd(_ fix: RecordedFix, home: String, before: String, after: String) -> Int? {
        guard home.hasSuffix(fix.span) else { return nil }
        return CaretMove.text(home: home, before: before, after: after).map { $0.count - fix.tail.count }
    }
}
