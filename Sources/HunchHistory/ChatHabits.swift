import Foundation
import HunchCore

/// How the user writes chat messages, for dictation's chat style (`ChatStyle`): sentence starts with a
/// capital against lowercase, messages ending in a period against no mark, and messages holding "!".
/// Counts only, never text. Counted from what the user typed where `ShorthandHabits` is (a chat screen,
/// the conversation not formal), never from accepted suggestions. Seeded once from the saved chat
/// sentences: capitals and "!" only, since a saved sentence doesn't say whether it ended its message.
/// Decays with a 30-day half-life like the shorthand counts.
public struct ChatHabits: Codable, Sendable, Equatable {
    /// A habit is read once this much (decayed) was seen of it; until then it is the casual default.
    public static let minSeen = 4.0
    /// Capitals and periods: at least this share of the time.
    public static let minShare = 0.5
    /// "!": in at least this share of messages.
    public static let exclamationShare = 0.15
    /// Message ends and "!" count only for messages of at least this many words ("ok" says little).
    public static let minWords = 3
    public static let halfLife: TimeInterval = 30 * 86_400

    /// Masses are as of this date (nil: nothing counted yet).
    public var asOf: Date?
    public var capitalStarts = 0.0
    public var lowerStarts = 0.0
    public var periodEnds = 0.0
    public var bareEnds = 0.0
    public var exclaimed = 0.0
    public var messages = 0.0
    /// The saved sentences were counted once.
    public var seeded = false

    public init() {}

    public var isEmpty: Bool { asOf == nil && !seeded }

    /// What one message (or saved sentence) shows.
    public struct Counts: Sendable, Equatable {
        public var capitalStarts = 0
        public var lowerStarts = 0
        public var periodEnds = 0
        public var bareEnds = 0
        public var exclaimed = 0
        public var messages = 0
        public init() {}
        public var isEmpty: Bool { self == Counts() }
    }

    /// Counts `text`, the user's own typing in one message. Line breaks split it into runs (they stand
    /// for text the user didn't type, or a typed line break); a sentence start is read at the start of a
    /// run only when `fromStart` says the first run began the message, and after ". ", "? " or "! ".
    /// `endsMessage`: the typing ran to the end of the message, so its last character is its ending.
    public static func count(_ text: String, fromStart: Bool, endsMessage: Bool) -> Counts {
        var c = Counts()
        let runs = text.split(separator: "\n", omittingEmptySubsequences: false)
        for (i, run) in runs.enumerated() {
            let chars = Array(run)
            var j = 0
            var atStart = i == 0 ? fromStart : false
            while j < chars.count {
                let ch = chars[j]
                if atStart, ch.isLetter {
                    if let capital = startsCapital(chars, at: j) {
                        if capital { c.capitalStarts += 1 } else { c.lowerStarts += 1 }
                    }
                    atStart = false
                } else if atStart, !ch.isWhitespace {
                    atStart = false
                }
                if ".?!。？！".contains(ch), j + 1 < chars.count, chars[j + 1].isWhitespace,
                   !(ch == "." && j > 0 && chars[j - 1] == ".") {
                    atStart = true
                }
                j += 1
            }
        }
        let words = text.split(whereSeparator: { $0.isWhitespace }).count
        if words >= minWords {
            c.messages = 1
            if text.contains("!") || text.contains("！") { c.exclaimed = 1 }
            if endsMessage, let last = text.trimmingCharacters(in: .whitespaces).last, !text.hasSuffix("\n") {
                let trimmed = text.trimmingCharacters(in: .whitespaces)
                if (last == "." && !trimmed.hasSuffix("..")) || last == "。" { c.periodEnds = 1 }
                else if last.isLetter || last.isNumber { c.bareEnds = 1 }
            }
        }
        return c
    }

    /// Whether the word at `i` starts with a capital; nil when the word says nothing about the habit
    /// ("I", "I'm", all caps like "OK", or a letter with no case such as Chinese).
    static func startsCapital(_ chars: [Character], at i: Int) -> Bool? {
        var end = i
        while end < chars.count, chars[end].isLetter || chars[end] == "'" || chars[end] == "\u{2019}" { end += 1 }
        let word = String(chars[i..<end])
        let first = chars[i]
        guard first.isCased else { return nil }
        let lower = word.lowercased()
        if lower == "i" || lower.hasPrefix("i'") || lower.hasPrefix("i\u{2019}") { return first.isUppercase ? nil : false }
        let letters = word.filter(\.isLetter)
        if letters.count >= 2, letters.allSatisfy(\.isUppercase) { return nil }
        return first.isUppercase
    }

    static func factor(from a: Date, to b: Date) -> Double {
        pow(0.5, max(0, b.timeIntervalSince(a)) / halfLife)
    }

    /// Adds one message (or sentence) at `date`. An older date than the counts' adds less.
    public mutating func add(_ c: Counts, at date: Date) {
        guard !c.isEmpty else { return }
        var weight = 1.0
        if let asOf {
            if date > asOf { scale(Self.factor(from: asOf, to: date)); self.asOf = date }
            else { weight = Self.factor(from: date, to: asOf) }
        } else {
            asOf = date
        }
        capitalStarts += Double(c.capitalStarts) * weight
        lowerStarts += Double(c.lowerStarts) * weight
        periodEnds += Double(c.periodEnds) * weight
        bareEnds += Double(c.bareEnds) * weight
        exclaimed += Double(c.exclaimed) * weight
        messages += Double(c.messages) * weight
    }

    private mutating func scale(_ f: Double) {
        capitalStarts *= f
        lowerStarts *= f
        periodEnds *= f
        bareEnds *= f
        exclaimed *= f
        messages *= f
    }

    /// The style dictation writes chats in now; each habit not seen enough yet is the casual default.
    public func style(now: Date = Date()) -> ChatStyle {
        let f = asOf.map { Self.factor(from: $0, to: now) } ?? 1
        func share(_ yes: Double, _ no: Double) -> Double? {
            let seen = (yes + no) * f
            return seen >= Self.minSeen ? yes / (yes + no) : nil
        }
        return ChatStyle(
            capitals: (share(capitalStarts, lowerStarts) ?? 0) >= Self.minShare,
            periods: (share(periodEnds, bareEnds) ?? 0) >= Self.minShare,
            exclamations: (share(exclaimed, messages - exclaimed) ?? 0) >= Self.exclamationShare)
    }
}
