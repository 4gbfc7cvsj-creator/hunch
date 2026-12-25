import Foundation

public typealias TokenID = Int32

/// Per-token facts computed once at model load from the vocabulary.
public struct TokenTraits: OptionSet, Sendable, Hashable {
    public let rawValue: UInt16
    public init(rawValue: UInt16) { self.rawValue = rawValue }
    public static let control = TokenTraits(rawValue: 1 << 0)
    public static let endOfGeneration = TokenTraits(rawValue: 1 << 1)
    public static let unused = TokenTraits(rawValue: 1 << 2)
    public static let byteFallback = TokenTraits(rawValue: 1 << 3)
    public static let leadingSpace = TokenTraits(rawValue: 1 << 4)
    public static let containsNewline = TokenTraits(rawValue: 1 << 5)
    public static let wordStart = TokenTraits(rawValue: 1 << 6)
    public static let punctuation = TokenTraits(rawValue: 1 << 7)
    public static let sentenceEnd = TokenTraits(rawValue: 1 << 8)
    public static let invalidUTF8Alone = TokenTraits(rawValue: 1 << 9)
    public static let containsComma = TokenTraits(rawValue: 1 << 10)
}

public protocol VocabularyTable: Sendable {
    var count: Int { get }
    func bytes(_ id: TokenID) -> ArraySlice<UInt8>
    func traits(_ id: TokenID) -> TokenTraits
    /// Token ids whose bytes are prefix-compatible with `required` (either one is a prefix of the other).
    func admissible(forRequired required: ArraySlice<UInt8>) -> [TokenID]
}

public struct SeqID: Hashable, Sendable {
    public let raw: Int32
    public init(_ raw: Int32) { self.raw = raw }
    public static let primary = SeqID(0)
}

/// What the session's KV cache can do beyond appending.
/// - `trimSuffix`: a partial `seq_rm` of the tail works.
/// - `none`: only a strict prefix extension is reusable; anything else is a cold prefill.
/// - `trimAndShift`: trimming works and the backend can re-rotate positions (`llama_memory_can_shift`),
///   so a run of cached tokens can be moved to earlier positions instead of being re-decoded.
/// - `checkpoint`: the cache can't be cut in place (a hybrid model's recurrent layers keep one
///   running state per sequence), but the session saves that state at chosen points and, asked to
///   trim, goes back to the nearest saved point at or before it and re-reads the rest. A trim may
///   therefore keep fewer tokens than asked for.
public enum ReuseCapability: Sendable, Equatable {
    case trimSuffix, none, trimAndShift, checkpoint

    /// Whether a trim of sequence 0 is allowed (exact, or back to a checkpoint).
    public var canTrim: Bool { self != .none }
}

public struct ReusePlan: Sendable, Equatable {
    public enum Action: Sendable, Equatable {
        case appendOnly(keep: Int)
        case trimAndAppend(keep: Int)
        case coldPrefill
        /// Keep `cached[0..<keep]`, drop `cached[keep..<keep+drop]`, and move the run
        /// `cached[keep+drop..<keep+drop+matched]`, which equals `next[keep+skip..<keep+skip+matched]`,
        /// to the positions `keep+skip...`. The `skip` tokens `next[keep..<keep+skip]` (re-tokenized
        /// window boundary) are decoded before the moved run; everything after it is decoded as usual.
        /// Requires `ReuseCapability.trimAndShift`.
        case removeAndShift(keep: Int, drop: Int, matched: Int, skip: Int)
    }
    public var action: Action
    public var tokensToDecode: Int
    public init(action: Action, tokensToDecode: Int) {
        self.action = action
        self.tokensToDecode = tokensToDecode
    }
}

public protocol ReusePlanning: Sendable {
    func plan(cached: [TokenID], next: [TokenID], capability: ReuseCapability) -> ReusePlan
}

public struct PromptSyncReport: Sendable, Equatable {
    public var decodedTokens: Int
    public var reusedTokens: Int
    public var duration: Duration
    public init(decodedTokens: Int, reusedTokens: Int, duration: Duration) {
        self.decodedTokens = decodedTokens
        self.reusedTokens = reusedTokens
        self.duration = duration
    }
}

/// Executor-confined view of a loaded model + context. Deliberately NOT Sendable:
/// it is only ever touched on the generation executor thread.
public protocol LanguageModelSession: AnyObject {
    var vocabulary: any VocabularyTable { get }
    var maxParallelSequences: Int { get }
    var reuseCapability: ReuseCapability { get }
    func tokenize(_ segments: [PromptSegment], addBOS: Bool) throws -> [TokenID]
    func syncPrompt(_ tokens: [TokenID], plan: ReusePlan) throws -> PromptSyncReport
    /// Copies the KV state of `source` into each target sequence.
    func fork(_ source: SeqID, into targets: [SeqID]) throws
    /// One batched decode appending one token to each listed sequence.
    func step(_ appends: [(SeqID, TokenID)]) throws
    /// Log-softmax of the last logits of `seq`, written into `buffer` (resized to the vocabulary size).
    func logProbs(_ seq: SeqID, into buffer: inout [Float]) throws
    func discard(_ seqs: [SeqID])
    var isCancellationRequested: Bool { get }
    /// Prompt tokens the session actually kept in sequence 0 (after a successful or failed sync).
    var retainedPromptTokens: [TokenID] { get }
    /// The model this session runs, so a job can tell it was framed for another one (a model swap
    /// queued ahead of it). nil when unknown (test fakes): no check.
    var modelEntryID: ModelEntryID? { get }
}

extension LanguageModelSession {
    public var modelEntryID: ModelEntryID? { nil }
    /// Sessions that can't report what they kept (test fakes) report nothing; callers then fall
    /// back to a conservative prefix.
    public var retainedPromptTokens: [TokenID] { [] }
}

/// Settings → General → "Suggestion confidence": the word-start confidence floor
/// (`DecodeConfig.wordStartMinFirstLogProb`), ordered from showing more to fewer. Saved as its own
/// field so Off round-trips (nil isn't encoded in `DecodeConfig`).
public enum SuggestionConfidence: String, Codable, Sendable, CaseIterable {
    case off
    case minus2_0 = "-2.0", minus1_75 = "-1.75", minus1_5 = "-1.5", minus1_25 = "-1.25", minus1_0 = "-1.0"

    public static let standard: SuggestionConfidence = .minus1_5

    /// nil = off.
    public var wordStartMinFirstLogProb: Float? { self == .off ? nil : Float(rawValue) }
}

/// How candidates are ranked. Competitors use `.sum` (design §5.2 update).
public enum ScoringRule: String, Codable, Sendable, CaseIterable { case sum, mean }

public struct DecodeConfig: Codable, Sendable, Equatable {
    /// A sentence end does not stop generation before this many words (LengthPreset.minWords).
    public var minWords: Int
    public var maxWords: Int
    public var maxTokens: Int
    /// Number of first-token branches, each extended greedily. 1 = plain greedy (M1).
    public var firstTokenFanout: Int
    public var scoring: ScoringRule
    /// Mean log-prob below this suppresses the suggestion (confidence floor). With the confidence
    /// trim on, it applies to the trimmed suggestion. Mid-word, `midWordMinMeanLogProb` replaces it.
    public var minMeanLogProb: Float
    /// Split floor (2026-11-18): at a word start (nothing of the next word typed yet), a first
    /// token below this suppresses the suggestion, on top of `minMeanLogProb`. Not for suggestions
    /// with CJK text. nil = off. See `ConfidenceFloor` in HunchDecode.
    public var wordStartMinFirstLogProb: Float?
    /// Set when "Start suggesting after: Auto" raised `wordStartMinFirstLogProb` for an early word on
    /// the line (`EarlyLineFloor`): how many words were on it. For diagnostics; never saved.
    public var earlyLineWords: Int?
    /// Split floor: mid-word (the caret ends a partial word), this replaces `minMeanLogProb`, only
    /// as a safety net against garbage. Not for suggestions with CJK text. nil = `minMeanLogProb`.
    public var midWordMinMeanLogProb: Float?
    /// Stop writing as soon as the first token fails `wordStartMinFirstLogProb`: the finished suggestion
    /// would be hidden anyway, so the rest is wasted work. Set per request by the engine (off for Chinese,
    /// Japanese and Korean text, which that floor doesn't apply to); never saved.
    public var stopsAtUnsureStart = false
    public var stopAtSentenceEnd: Bool
    public var stopAtComma: Bool
    public var allowNewline: Bool
    /// Confidence trim: when per-token confidence drops partway through a suggestion, cut it at the
    /// last clause end before the drop (else the last whole word). See `ConfidenceTrim` in HunchDecode.
    public var trimEnabled: Bool
    /// A drop is the first token where the mean log-prob of `trimWindow` tokens (it and the ones
    /// after it, fewer at the end) is below this.
    public var trimDropLogProb: Float
    public var trimWindow: Int
    /// Below `minWords`, the end of the model's turn and a newline don't end the suggestion: the
    /// best ordinary token is taken instead, so it goes on into the next sentence. Not for
    /// suggestions with CJK text. The app turns it on for `LengthPreset.holdsEnd`; the eval's
    /// `--hold-end on|off` overrides it.
    public var holdEndBelowMinWords: Bool
    /// With the hold, text added past the held end must average at least this log-prob per token,
    /// else the suggestion falls back to the text before the hold. Judged 2026-11-05 at Ultra
    /// (E4B): tails below -1.4 were mostly rated unrealistic.
    public var holdTailMinLogProb: Float
    public static let defaultHoldTailMinLogProb: Float = -1.4
    /// Long when confident (quality-2, 2026-11-28): past `maxWords`, a suggestion may go on up to this many
    /// words while the mean log-prob of its tokens so far stays at or above `confidentMeanLogProb`.
    /// nil = off (the word limit is `maxWords`).
    public var confidentMaxWords: Int?
    public var confidentMeanLogProb: Float = -0.5
    /// Dynamic length (crunch job 18, off by default): the length follows the model's confidence instead
    /// of `maxWords`. nil = off. When on, `maxWords`/`confidentMaxWords` are ignored for the word limit.
    public var dynamicLength: DynamicLength?
    /// The most words any suggestion can have with this config.
    public var wordCeiling: Int {
        if let dynamicLength { return dynamicLength.ceiling }
        return max(maxWords, confidentMaxWords ?? maxWords)
    }

    /// Tuned 2026-11-05 on 698 judged suggestions (E4B/E2B, medium length): the trim at -1.5 over
    /// one token touched 13 % of the judges' lows and 0.7 % of the well-rated ones; raising the
    /// floor anywhere up to -1.5 hid nothing judged, so it stays at -2.5.
    public static let defaultMinMeanLogProb: Float = -2.5
    /// Split floor, measured 2026-11-18 on floor-off replays (docs/features/confidence-floor-study-20261118.md):
    /// mean confidence barely predicts acceptance mid-word (~40 % taken even below -3), while at word
    /// starts the first token's log-prob separates taken from ignored suggestions best. -1.0 hid too
    /// much in use; -1.5 hides 18 % of word-start suggestions on the captures, of which 8 % were taken.
    /// The app's value comes from `SuggestionConfidence` (Settings → General); this is the eval's.
    public static let defaultWordStartMinFirstLogProb: Float = -1.5
    public static let defaultMidWordMinMeanLogProb: Float = -8.0
    public static let defaultTrimDropLogProb: Float = -1.5
    public static let defaultTrimWindow = 1

    public init(minWords: Int = 2, maxWords: Int = 4, maxTokens: Int = 24, firstTokenFanout: Int = 1, scoring: ScoringRule = .sum,
                minMeanLogProb: Float = DecodeConfig.defaultMinMeanLogProb,
                wordStartMinFirstLogProb: Float? = DecodeConfig.defaultWordStartMinFirstLogProb,
                midWordMinMeanLogProb: Float? = DecodeConfig.defaultMidWordMinMeanLogProb, stopAtSentenceEnd: Bool = true,
                stopAtComma: Bool = false, allowNewline: Bool = false, trimEnabled: Bool = true,
                trimDropLogProb: Float = DecodeConfig.defaultTrimDropLogProb,
                trimWindow: Int = DecodeConfig.defaultTrimWindow, holdEndBelowMinWords: Bool = false,
                holdTailMinLogProb: Float = DecodeConfig.defaultHoldTailMinLogProb) {
        self.minWords = minWords
        self.maxWords = maxWords
        self.maxTokens = maxTokens
        self.firstTokenFanout = firstTokenFanout
        self.scoring = scoring
        self.minMeanLogProb = minMeanLogProb
        self.wordStartMinFirstLogProb = wordStartMinFirstLogProb
        self.midWordMinMeanLogProb = midWordMinMeanLogProb
        self.stopAtSentenceEnd = stopAtSentenceEnd
        self.stopAtComma = stopAtComma
        self.allowNewline = allowNewline
        self.trimEnabled = trimEnabled
        self.trimDropLogProb = trimDropLogProb
        self.trimWindow = trimWindow
        self.holdEndBelowMinWords = holdEndBelowMinWords
        self.holdTailMinLogProb = holdTailMinLogProb
    }

    private enum CodingKeys: String, CodingKey {
        case minWords, maxWords, maxTokens, firstTokenFanout, scoring, minMeanLogProb, wordStartMinFirstLogProb,
             midWordMinMeanLogProb, stopAtSentenceEnd, stopAtComma,
             allowNewline, trimEnabled, trimDropLogProb, trimWindow, holdEndBelowMinWords, holdTailMinLogProb,
             confidentMaxWords, confidentMeanLogProb, dynamicLength
    }

    /// Keys added later are optional, so settings files written before them still decode.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = DecodeConfig()
        minWords = try c.decodeIfPresent(Int.self, forKey: .minWords) ?? d.minWords
        maxWords = try c.decodeIfPresent(Int.self, forKey: .maxWords) ?? d.maxWords
        maxTokens = try c.decodeIfPresent(Int.self, forKey: .maxTokens) ?? d.maxTokens
        firstTokenFanout = try c.decodeIfPresent(Int.self, forKey: .firstTokenFanout) ?? d.firstTokenFanout
        scoring = try c.decodeIfPresent(ScoringRule.self, forKey: .scoring) ?? d.scoring
        minMeanLogProb = try c.decodeIfPresent(Float.self, forKey: .minMeanLogProb) ?? d.minMeanLogProb
        // Files written before the split floor (and nil, which encoding omits) get the defaults.
        wordStartMinFirstLogProb = try c.decodeIfPresent(Float.self, forKey: .wordStartMinFirstLogProb)
            ?? d.wordStartMinFirstLogProb
        midWordMinMeanLogProb = try c.decodeIfPresent(Float.self, forKey: .midWordMinMeanLogProb) ?? d.midWordMinMeanLogProb
        stopAtSentenceEnd = try c.decodeIfPresent(Bool.self, forKey: .stopAtSentenceEnd) ?? d.stopAtSentenceEnd
        stopAtComma = try c.decodeIfPresent(Bool.self, forKey: .stopAtComma) ?? d.stopAtComma
        allowNewline = try c.decodeIfPresent(Bool.self, forKey: .allowNewline) ?? d.allowNewline
        trimEnabled = try c.decodeIfPresent(Bool.self, forKey: .trimEnabled) ?? d.trimEnabled
        trimDropLogProb = try c.decodeIfPresent(Float.self, forKey: .trimDropLogProb) ?? d.trimDropLogProb
        trimWindow = try c.decodeIfPresent(Int.self, forKey: .trimWindow) ?? d.trimWindow
        holdEndBelowMinWords = try c.decodeIfPresent(Bool.self, forKey: .holdEndBelowMinWords) ?? d.holdEndBelowMinWords
        holdTailMinLogProb = try c.decodeIfPresent(Float.self, forKey: .holdTailMinLogProb) ?? d.holdTailMinLogProb
        confidentMaxWords = try c.decodeIfPresent(Int.self, forKey: .confidentMaxWords)
        confidentMeanLogProb = try c.decodeIfPresent(Float.self, forKey: .confidentMeanLogProb) ?? d.confidentMeanLogProb
        dynamicLength = try c.decodeIfPresent(DynamicLength.self, forKey: .dynamicLength)
    }
}

public enum StopReason: String, Sendable, Codable {
    /// Partial result delivered through `onPartial`; generation has not finished.
    case inProgress
    case wordBudget, sentenceEnd, comma, endOfGeneration, newline, tokenCap, lowConfidence, cancelled
    /// Cut back by the confidence trim (`DecodeConfig.trimEnabled`).
    case confidenceTrim
    /// Dynamic length: the next word would have gone past the room on the caret line.
    case room
    /// Dynamic length: the running confidence fell below the threshold, so no more words were added.
    case confidenceStop
    /// Dynamic length: the time budget ran out.
    case timeBudget
}

/// How a dynamic-length suggestion got its length, for the diagnostic console and the debug log.
public struct DynamicLengthTrace: Sendable, Equatable {
    /// One perf.log field set (debug logging only): settings, what was written, why it stopped, the cut
    /// back. Counts and scores only, never text.
    public var logFields: String {
        func f(_ v: Float) -> String { String(format: "%.2f", Double(v)) }
        let rise = riseTo.map { ",rise\(f($0))@\(riseBy.map(String.init) ?? "-")" } ?? ""
        var s = "dyn=start\(startWords.map(String.init) ?? "-"),T\(f(threshold))\(rise),cap\(ceiling),room\(roomCharacters.map(String.init) ?? "none")"
            + " dynWrote=\(generatedWords) dynMean=\(f(generatedMean)) dynStop=\(stop.rawValue)"
        if let cutBackTo {
            s += " dynCutBack=\(cutBackTo) dynFromMean=\(f(trimmedMean ?? generatedMean)) dynKeptMean=\(keptMean.map(f) ?? "-")"
        }
        return s
    }

    /// The words it starts with (`DynamicLength.startWords`), the threshold and the room it ran under.
    public var startWords: Int?
    public var threshold: Float
    /// The rising floor's end bar and the word it's reached by (nil = flat `threshold`).
    public var riseTo: Float?
    public var riseBy: Int?
    public var ceiling: Int
    public var roomCharacters: Int?
    /// The bar word `word` had to meet to be added past the start (the rising floor, else `threshold`).
    public func extendBar(forWord word: Int) -> Float {
        var d = DynamicLength(rule: .mean, threshold: threshold, ceiling: ceiling)
        d.startWords = startWords
        d.riseTo = riseTo
        d.riseBy = riseBy
        return d.extendBar(forWord: word)
    }
    /// Words written before any cut, and why writing stopped (`room`, `confidenceStop`, `wordBudget`
    /// for the word ceiling, `endOfGeneration`, `newline`, …).
    public var generatedWords: Int
    public var generatedMean: Float
    public var stop: StopReason
    /// Cut back because the whole wasn't confident enough: words and mean kept (nil = no cut back).
    public var cutBackTo: Int?
    public var keptMean: Float?
    /// The mean the cut back started from: after the ordinary confidence trim, when that cut first.
    public var trimmedMean: Float?
    public init(startWords: Int?, threshold: Float, ceiling: Int, roomCharacters: Int?, generatedWords: Int,
                generatedMean: Float, stop: StopReason, cutBackTo: Int? = nil, keptMean: Float? = nil) {
        self.startWords = startWords
        self.threshold = threshold
        self.ceiling = ceiling
        self.roomCharacters = roomCharacters
        self.generatedWords = generatedWords
        self.generatedMean = generatedMean
        self.stop = stop
        self.cutBackTo = cutBackTo
        self.keptMean = keptMean
    }
}

public struct Candidate: Sendable, Equatable {
    /// Generated text with the required prefix already removed. Empty means the model produced
    /// only the forced required prefix (nothing new to show).
    public var text: String
    public var tokens: [TokenID]
    public var meanLogProb: Float
    public var totalLogProb: Float
    public var stop: StopReason
    /// The first visible token's log-prob (nil when unknown or nothing scored yet). Lets a streamed
    /// partial be held to the word-start confidence floor before the suggestion is finished.
    public var firstLogProb: Float?
    /// Dynamic length only: how the length came about (diagnostics).
    public var dynamic: DynamicLengthTrace?
    public init(text: String, tokens: [TokenID], meanLogProb: Float, totalLogProb: Float, stop: StopReason,
                firstLogProb: Float? = nil, dynamic: DynamicLengthTrace? = nil) {
        self.dynamic = dynamic
        self.firstLogProb = firstLogProb
        self.text = text
        self.tokens = tokens
        self.meanLogProb = meanLogProb
        self.totalLogProb = totalLogProb
        self.stop = stop
    }
}

public protocol CompletionSearching {
    func search(in session: any LanguageModelSession, requiredPrefix: [UInt8], config: DecodeConfig,
                onPartial: (Candidate) -> Void) throws -> [Candidate]
}

/// Dynamic suggestion length (crunch job 18): each new word past the first is added only while the
/// confidence rule holds, up to `ceiling` words. The rule is checked at the token that would start the
/// next word, so the suggestion always ends at a word boundary.
public struct DynamicLength: Codable, Sendable, Equatable {
    public enum Rule: String, Codable, Sendable {
        /// Mean log-prob of the suggestion's tokens so far, with the new word's first token.
        case mean
        /// Log-prob of the new word's first token alone (catches a sudden drop a confident start hides).
        case word
    }
    public var rule: Rule
    /// The next word is added only while the rule's value is at or above this.
    public var threshold: Float
    /// Hard word limit.
    public var ceiling: Int
    /// Room in the field, in characters from the caret (the user, 2026-11-28: the ceiling is how much fits,
    /// not a word count). No new word starts once the suggestion has this many characters. nil = none.
    public var ceilingChars: Int?
    /// Past `freeWords`, no new word starts once the search has run this many milliseconds (nil = no budget).
    public var budgetMs: Int?
    public var freeWords: Int
    /// v2 (the user's design, 2026-11-28): generate `startWords` (Medium 4, Long 7) first; if its mean
    /// log-prob is at or above `threshold`, keep adding words while the running mean holds (up to the room);
    /// else cut words off the end until the mean is at or above `threshold` (one word at least).
    /// nil = v1 (every word past the first checked by `rule`). Sentence ends don't stop a v2 suggestion.
    public var startWords: Int?
    /// The fewest words the cut-back (v2) or the confidence rule (v1) may leave (crunch job 54). nil = 1
    /// (today). A word past the first is still left off when the words before it end a sentence (unless the
    /// first word finishes a half-typed word: `mplete.` goes on to the next sentence's first word) or it
    /// would run past the room (`ceilingChars`), and of course when the text has fewer words. A mid-word
    /// suggestion's finished word is word 1.
    public var minWords: Int?
    /// v2's rising floor (the user's pick, 2026-12-04, docs/features/length-gates-results-20261204.md): past the
    /// start, the running-mean bar for the next word rises in a straight line from `threshold` at `startWords`
    /// to `riseTo` at word `riseBy`, then holds. Long suggestions mostly end at 8–9 words; text that stays very
    /// sure (a quote, a copy) still runs on. nil = the flat `threshold`. The cut-back keeps `threshold`.
    public var riseTo: Float?
    public var riseBy: Int?

    /// The running-mean bar word `word` must meet to be added past the start.
    public func extendBar(forWord word: Int) -> Float {
        guard let riseTo, let riseBy, let start = startWords, riseBy > start, word > start else { return threshold }
        let t = min(1, Float(word - start) / Float(riseBy - start))
        return max(threshold, threshold + (riseTo - threshold) * t)
    }

    public init(rule: Rule = .mean, threshold: Float = -0.5, ceiling: Int = 15, ceilingChars: Int? = nil,
                budgetMs: Int? = nil, freeWords: Int = 4) {
        self.ceilingChars = ceilingChars
        self.startWords = nil
        self.rule = rule
        self.threshold = threshold
        self.ceiling = ceiling
        self.budgetMs = budgetMs
        self.freeWords = freeWords
    }

    /// The app's dynamic length (crunch job 18, the user's pick 2026-11-28, judged +2.20 words on test vs
    /// Medium): start with 7 words, extend while the running mean log-prob stays at or above the bar, else cut
    /// back toward one word. The bar is −0.9 through word 7 and rises to −0.5 by word 10 (2026-12-04: about one
    /// unused word less per long suggestion, no measurable loss of taken words). At most 15 words: judges took
    /// nothing past that. The room on the caret line (`ceilingChars`) is set per request.
    public static let app: DynamicLength = {
        var d = DynamicLength(rule: .mean, threshold: -0.9, ceiling: 15)
        d.startWords = 7
        d.riseTo = -0.5
        d.riseBy = 10
        if appMinWords > 1 { d.minWords = appMinWords }
        return d
    }()

    /// The word minimum (crunch job 54): 2 by default (the user, 2026-11-30: a lone word barely feels like
    /// autocomplete; a 2nd word shows where it's going). Where the model ends the text after one word, it stays
    /// one word: no word is forced. Back to 1 with `defaults write <bundle id> HunchDynamicMinWords -int 1` or
    /// `HUNCH_DYNAMIC_MIN_WORDS=1`. Read once.
    public static let appMinWords: Int = {
        if let env = ProcessInfo.processInfo.environment["HUNCH_DYNAMIC_MIN_WORDS"], let n = Int(env) { return max(1, n) }
        return max(1, UserDefaults.standard.object(forKey: "HunchDynamicMinWords") as? Int ?? 2)
    }()

    /// The decode settings dynamic length needs on top of `decode` (as the eval's `--dynamic` with a start
    /// length applies them): no word minimum, no held end, sentence ends don't stop it, token room for 15
    /// words of CJK text. `roomCharacters` nil = no room limit (the word ceiling still holds).
    public static func apply(_ dynamic: DynamicLength = .app, roomCharacters: Int?, to decode: inout DecodeConfig) {
        var dynamic = dynamic
        if let roomCharacters { dynamic.ceilingChars = max(1, roomCharacters) }
        decode.dynamicLength = dynamic
        decode.maxWords = dynamic.ceiling
        decode.minWords = 1
        decode.holdEndBelowMinWords = false
        if dynamic.startWords != nil { decode.stopAtSentenceEnd = false }
        decode.maxTokens = max(decode.maxTokens, dynamic.ceiling <= 15 ? LengthPreset.ultra.maxTokens : dynamic.ceiling * 3 + 3)
    }
}
