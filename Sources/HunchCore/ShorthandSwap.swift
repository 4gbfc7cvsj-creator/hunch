// The user's own chat shorthand in suggestions: in a conversation read as casual, a spelled-out phrase in
// a suggestion ("right now") is swapped for the shorthand the user usually types for it ("rn"). Only
// shorthand the user types more often than the long form qualifies (`ShorthandProfile`, kept by
// `ShorthandHabits` in HunchHistory), and a suggestion gets at most as many swaps as the user's own casual
// messages usually hold. The swap runs on the model's text, after the model; the prompt is unchanged.
// Table written by hand from `ChatShorthand` (HunchText); no published list copied.
import Foundation

/// The shorthand the user usually types, and how many swaps one suggestion may get.
public struct ShorthandProfile: Sendable, Equatable {
    /// Qualifying shorthand (lowercased) → the form the user last typed it in and its use mass.
    public var forms: [String: Form]
    /// At most this many swaps per suggestion.
    public var cap: Int

    public struct Form: Sendable, Equatable {
        public var written: String
        public var uses: Double
        /// What it stands for (lowercased, straight apostrophes): the table's long forms plus any the user
        /// added. Nil: the table's.
        public var longs: [String]?
        public init(written: String, uses: Double, longs: [String]? = nil) {
            self.written = written
            self.uses = uses
            self.longs = longs
        }
    }

    public init(forms: [String: Form] = [:], cap: Int = 1) {
        self.forms = forms
        self.cap = cap
    }

    public var isEmpty: Bool { forms.isEmpty || cap < 1 }
    public static let empty = ShorthandProfile()
}

public enum ShorthandSwap {
    /// One shorthand and the spelled-out forms it stands for (lowercased, straight apostrophes).
    public struct Pair: Sendable {
        public let short: String
        public let longs: [String]
    }

    /// Shorthand → what it stands for. A long form may have several shorthands ("because": bc, cuz); the
    /// one the user types most wins. Shorthand with more than one common meaning ("ya", "n", "w") is left out.
    public static let pairs: [Pair] = [
        ("rn", ["right now"]), ("tbh", ["to be honest"]), ("tbf", ["to be fair"]),
        ("idk", ["i don't know", "i do not know"]), ("idc", ["i don't care"]),
        ("idek", ["i don't even know"]), ("idrk", ["i don't really know"]),
        ("btw", ["by the way"]), ("omw", ["on my way"]), ("otw", ["on the way"]), ("lmk", ["let me know"]),
        ("ofc", ["of course"]), ("nvm", ["never mind", "nevermind"]), ("np", ["no problem"]),
        ("ngl", ["not gonna lie", "not going to lie"]), ("imo", ["in my opinion"]),
        ("imho", ["in my humble opinion", "in my honest opinion"]), ("fyi", ["for your information"]),
        ("asap", ["as soon as possible"]), ("atm", ["at the moment"]), ("iirc", ["if i remember correctly"]),
        ("afaik", ["as far as i know"]), ("brb", ["be right back"]), ("ttyl", ["talk to you later"]),
        ("gtg", ["got to go", "gotta go", "have to go"]), ("g2g", ["got to go", "gotta go", "have to go"]),
        ("cya", ["see you", "see ya"]), ("hbu", ["how about you"]), ("wbu", ["what about you"]),
        ("wyd", ["what are you doing", "what you doing"]), ("hru", ["how are you"]),
        ("wdym", ["what do you mean"]), ("wdyt", ["what do you think"]), ("ikr", ["i know right"]),
        ("ik", ["i know"]), ("yk", ["you know"]), ("ily", ["i love you"]), ("istg", ["i swear to god"]),
        ("tysm", ["thank you so much", "thanks so much"]), ("ty", ["thank you"]),
        ("thx", ["thanks"]), ("thnx", ["thanks"]), ("thanx", ["thanks"]), ("pls", ["please"]), ("plz", ["please"]),
        ("bc", ["because"]), ("bcs", ["because"]), ("bcos", ["because"]), ("cuz", ["because"]), ("cus", ["because"]),
        ("u", ["you"]), ("r", ["are"]), ("ur", ["your", "you're"]), ("urself", ["yourself"]),
        ("ppl", ["people"]), ("abt", ["about"]), ("smth", ["something"]), ("sth", ["something"]),
        ("rly", ["really"]), ("srsly", ["seriously"]), ("tho", ["though"]),
        ("prob", ["probably"]), ("probs", ["probably"]), ("prolly", ["probably"]),
        ("obv", ["obviously"]), ("obvs", ["obviously"]), ("obvi", ["obviously"]),
        ("tmr", ["tomorrow"]), ("tmrw", ["tomorrow"]), ("2mrw", ["tomorrow"]), ("tonite", ["tonight"]),
        ("wknd", ["weekend"]), ("bday", ["birthday"]), ("hbd", ["happy birthday"]),
        ("gm", ["good morning"]), ("gn", ["good night", "goodnight"]), ("convo", ["conversation"]),
        ("convos", ["conversations"]), ("fav", ["favorite", "favourite"]), ("fave", ["favorite", "favourite"]),
        ("vid", ["video"]), ("vids", ["videos"]), ("ok", ["okay"]), ("k", ["okay"]), ("kk", ["okay"]),
        ("yea", ["yeah"]), ("yh", ["yeah"]), ("sry", ["sorry"]), ("srry", ["sorry"]),
        ("nm", ["not much", "nothing much"]), ("b4", ["before"]), ("l8r", ["later"]),
        ("yw", ["you're welcome"]), ("jk", ["just kidding"]), ("fr", ["for real"]),
        ("omg", ["oh my god", "oh my gosh"]), ("bf", ["boyfriend"]), ("gf", ["girlfriend"]),
    ].map { Pair(short: $0.0, longs: $0.1) }

    /// Shorthand → its pair.
    public static let byShort: [String: Pair] = Dictionary(pairs.map { ($0.short, $0) }, uniquingKeysWith: { a, _ in a })

    /// Every long form, each with its words.
    static let longWords: [String: [String]] = {
        var out: [String: [String]] = [:]
        for p in pairs { for l in p.longs { out[l] = l.split(separator: " ").map(String.init) } }
        return out
    }()

    /// The longest long form, in words.
    static let maxLongWords = longWords.values.map(\.count).max() ?? 1

    // MARK: Words

    /// A word of the text: letters, digits and apostrophes inside a word ("you're"), with its range.
    public struct Token: Sendable {
        public var word: String          // lowercased, straight apostrophes
        public var range: Range<String.Index>
    }

    static func isWordChar(_ c: Character) -> Bool { c.isLetter || c.isNumber }
    static func isApostrophe(_ c: Character) -> Bool { c == "'" || c == "\u{2019}" }

    public static func tokens(_ text: String) -> [Token] {
        var out: [Token] = []
        var i = text.startIndex
        while i < text.endIndex {
            guard isWordChar(text[i]) else { i = text.index(after: i); continue }
            let start = i
            var j = i
            while j < text.endIndex {
                if isWordChar(text[j]) { j = text.index(after: j); continue }
                // An apostrophe between letters stays in the word.
                if isApostrophe(text[j]) {
                    let n = text.index(after: j)
                    if n < text.endIndex, isWordChar(text[n]) { j = n; continue }
                }
                break
            }
            let word = String(text[start..<j]).lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            out.append(Token(word: word, range: start..<j))
            i = j
        }
        return out
    }

    /// A character next to a match that joins it to something else ("you-know-who", "@you", "a/b").
    static func joins(_ c: Character) -> Bool {
        isWordChar(c) || "-_/@#&+=~*".contains(c) || isApostrophe(c)
    }

    /// Tokens `a` and `b` are next to each other with one plain space between.
    static func spaced(_ text: String, _ a: Token, _ b: Token) -> Bool {
        text[a.range.upperBound..<b.range.lowerBound] == " "
    }

    // MARK: Counting (what the user typed)

    /// What one stretch of the user's typing holds: shorthand uses, long-form uses and the number of
    /// shorthand words in it (for the per-message cap).
    public struct Counts: Sendable, Equatable {
        public var short: [String: Int] = [:]
        /// The form of each shorthand as typed last ("rn", "Rn").
        public var written: [String: String] = [:]
        public var long: [String: Int] = [:]
        public var shorthandWords = 0
        public var isEmpty: Bool { short.isEmpty && long.isEmpty }
        public init() {}
    }

    /// Counts shorthand and spelled-out forms in text the user typed. Every long form is counted on its
    /// own ("thank you" counts for ty, its "you" for u).
    /// `extra`: the user's own shorthand → what it stands for, counted like the table's.
    public static func count(_ text: String, extra: [String: [String]] = [:]) -> Counts {
        var c = Counts()
        let toks = tokens(text)
        var phrases = longWords
        for longs in extra.values { for l in longs where phrases[l] == nil { phrases[l] = l.split(separator: " ").map(String.init) } }
        for (i, t) in toks.enumerated() {
            if byShort[t.word] != nil || extra[t.word] != nil, standsAlone(text, toks[i].range) {
                c.short[t.word, default: 0] += 1
                c.written[t.word] = String(text[t.range])
                c.shorthandWords += 1
            }
        }
        for (long, words) in phrases {
            var i = 0
            while i + words.count <= toks.count {
                if matches(words, toks, at: i, in: text) {
                    c.long[long, default: 0] += 1
                    i += words.count
                } else { i += 1 }
            }
        }
        return c
    }

    static func standsAlone(_ text: String, _ r: Range<String.Index>) -> Bool {
        if r.lowerBound > text.startIndex, joins(text[text.index(before: r.lowerBound)]) { return false }
        if r.upperBound < text.endIndex, joins(text[r.upperBound]) { return false }
        return true
    }

    static func matches(_ words: [String], _ toks: [Token], at i: Int, in text: String) -> Bool {
        guard i + words.count <= toks.count else { return false }
        for k in 0..<words.count {
            guard toks[i + k].word == words[k] else { return false }
            if k > 0, !spaced(text, toks[i + k - 1], toks[i + k]) { return false }
        }
        return standsAlone(text, toks[i].range.lowerBound..<toks[i + words.count - 1].range.upperBound)
    }

    // MARK: Swapping (what the model wrote)

    /// One swap made.
    public struct Swap: Sendable, Equatable {
        public var long: String
        public var short: String
    }

    /// `text` with up to `profile.cap` spelled-out phrases swapped for the user's shorthand, left to right
    /// (so a streamed partial's swaps are always the start of the finished suggestion's).
    /// `continuesWord`: the text starts inside a word the user is typing; that first word is theirs and
    /// never swapped. `partial`: the text is still being written; a phrase that may still be growing at its
    /// end ("right", "thank you" before "so much") is held back, so the shown text never changes under the
    /// user.
    public static func apply(_ text: String, profile: ShorthandProfile, continuesWord: Bool = false,
                             partial: Bool = false) -> (text: String, swaps: [Swap]) {
        guard !profile.isEmpty, !text.isEmpty else { return (text, []) }
        let choice = choices(profile)
        guard !choice.isEmpty else { return (text, []) }
        var toks = tokens(text)
        var work = text
        if partial, let cut = pendingStart(text, toks, choice: choice) {
            work = String(text[..<toks[cut].range.lowerBound])
            toks = tokens(work)
        }
        var swaps: [(range: Range<String.Index>, Swap)] = []
        let longest = choice.keys.map { words($0).count }.max() ?? 1
        var i = continuesWord && text.first.map(isWordChar) == true ? 1 : 0
        while i < toks.count, swaps.count < profile.cap {
            var hit: (n: Int, long: String)?
            for n in stride(from: min(longest, toks.count - i), through: 1, by: -1) {
                let phrase = toks[i..<i + n].map(\.word).joined(separator: " ")
                guard choice[phrase] != nil, matches(words(phrase), toks, at: i, in: work) else { continue }
                hit = (n, phrase)
                break
            }
            if let hit, let short = choice[hit.long] {
                let r = toks[i].range.lowerBound..<toks[i + hit.n - 1].range.upperBound
                swaps.append((r, Swap(long: hit.long, short: profile.forms[short]?.written ?? short)))
                i += hit.n
            } else { i += 1 }
        }
        guard !swaps.isEmpty else { return (work, []) }
        var out = work
        for (r, s) in swaps.reversed() { out.replaceSubrange(r, with: s.short) }
        return (out, swaps.map(\.1))
    }

    static func words(_ phrase: String) -> [String] {
        longWords[phrase] ?? phrase.split(separator: " ").map(String.init)
    }

    /// Long form → the qualifying shorthand the user types most for it.
    static func choices(_ profile: ShorthandProfile) -> [String: String] {
        var best: [String: (short: String, uses: Double)] = [:]
        for (short, form) in profile.forms {
            guard let longs = form.longs ?? byShort[short]?.longs else { continue }
            for l in longs where best[l].map({ form.uses > $0.uses || (form.uses == $0.uses && short < $0.short) }) ?? true {
                best[l] = (short, form.uses)
            }
        }
        return best.mapValues(\.short)
    }

    /// The first token of a run at the end of a partial that could still become a swapped phrase: its
    /// words start a long form, the last one possibly unfinished (no space after it yet), or the run is a
    /// whole long form that a longer one starts with. Nil when nothing at the end is pending.
    static func pendingStart(_ text: String, _ toks: [Token], choice: [String: String]) -> Int? {
        guard !toks.isEmpty else { return nil }
        let lastOpen = toks.last!.range.upperBound == text.endIndex
        let longs = choice.keys.map(words)
        let longest = longs.map(\.count).max() ?? 1
        for start in max(0, toks.count - longest)..<toks.count {
            let run = Array(toks[start...])
            guard zip(run, run.dropFirst()).allSatisfy({ spaced(text, $0, $1) }) else { continue }
            if start > 0, toks[start - 1].range.upperBound == toks[start].range.lowerBound { continue }
            // After the run only spaces may follow (an open word, or a space before the next one).
            guard text[run.last!.range.upperBound...].allSatisfy({ $0 == " " }) else { continue }
            let pending = longs.contains { words in
                guard run.count <= words.count else { return false }
                for k in 0..<run.count - 1 where run[k].word != words[k] { return false }
                let last = run[run.count - 1].word, want = words[run.count - 1]
                return lastOpen ? want.hasPrefix(last) : (last == want && run.count < words.count)
            }
            if pending { return start }
        }
        return nil
    }
}
