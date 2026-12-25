import Foundation

/// "Start suggesting after: Auto": once `HunchSettings.autoStartMinWords` words are on the line, the
/// model decides when to start. Early in a line it has little to go on, so for the first three words
/// (`EarlyLineTuning`):
/// - at a word start, the first-token floor (`DecodeConfig.wordStartMinFirstLogProb`, from
///   "Suggestion confidence") goes up by that word's raise;
/// - mid-word (completing a word being typed), the average floor goes up from the safety net
///   (`midWordMinMeanLogProb`, -8) to that word's mid-word floor.
/// From the fourth word on, both are the ordinary ones. A half-typed word counts, so the first word's
/// own completion is word 1.
///
/// A new sentence further along the line starts over (`TypedWords.inNewSentence`): right after its start and
/// for its first three words the word-start floor gets the same raises (word 1's before any word), and its
/// first word the mid-word floor. Its second and third words keep the ordinary mid-word floor: by then the
/// letters typed plus the text before them are enough. From the live log, 4,755 suggestions (2026-12-21,
/// `docs/features/sentence-start-results-20261221.md`): right after a full stop 1.8 % were taken, against
/// 11 % overall.
///
/// With "Suggestion confidence" off there is no word-start floor to raise; the mid-word floors still
/// apply.
public enum EarlyLineFloor {
    /// The last word of a line, or of a new sentence, that counts as early.
    static let lastEarlyWord = 3

    /// Whether the caret is in the early words of its line, or of a new sentence on it.
    public static func isEarly(_ before: String, surface: SurfaceKind) -> Bool {
        TypedWords.onCurrentLine(before, surface: surface) <= lastEarlyWord
            || (TypedWords.inNewSentence(before, surface: surface).map { $0 <= lastEarlyWord } ?? false)
    }

    /// Applies Auto's early floors to `decode` for text `before` on `surface`. Leaves it alone past the
    /// early words; records the word count for diagnostics when it changed anything.
    public static func apply(before: String, surface: SurfaceKind, tuning: EarlyLineTuning = EarlyLineTuning(),
                             to decode: inout DecodeConfig) {
        let onLine = TypedWords.onCurrentLine(before, surface: surface)
        let inSentence = onLine > lastEarlyWord ? TypedWords.inNewSentence(before, surface: surface) : nil
        // Before any word of a new sentence: word 1's raise.
        let words = inSentence.map { max($0, 1) } ?? onLine
        var changed = false
        if let base = decode.wordStartMinFirstLogProb, let raise = tuning.raise(wordsOnLine: words), raise > 0 {
            decode.wordStartMinFirstLogProb = base + raise
            changed = true
        }
        if inSentence.map({ $0 <= 1 }) ?? true, let early = tuning.midWordFloor(wordsOnLine: words) {
            let current = decode.midWordMinMeanLogProb ?? decode.minMeanLogProb
            if early > current {
                decode.midWordMinMeanLogProb = early
                changed = true
            }
        }
        if changed { decode.earlyLineWords = words }
    }
}

/// Auto's early-line floors for words 1, 2 and 3 of a line (log-probabilities). EXPERIMENTAL: tuned
/// with the sliders in Settings → General → Experimental; the eval reads them from a settings file.
///
/// Defaults (2026-12-01): word-start raises of 1.45, 1.25, 0.75 (at the standard -1.5 the bars are
/// -0.05 = 95 %, -0.25 = 78 %, -0.75 = 47 %), and mid-word floors of -0.35, -0.5, -0.5 on the average
/// per token (the ordinary mid-word floor is -8). Picked from the judged early-line sweep (job 58,
/// `docs/features/early-sweep-results-20261201.md`: 550 dev moments, E4B, three Opus judges each) so
/// words 1-3 all show about half as often as the earlier hand-tuned values (1.45/0.95/0.35,
/// -0.5/-1.75/-4.5) with precision at least as high; Hunch leans toward finishing lines rather than
/// starting them. Word 1 mid-word past -0.30 did not raise precision, hence -0.35 and the range's stop
/// at -0.25.
public struct EarlyLineTuning: Codable, Sendable, Equatable {
    public var raise1: Double = 1.45
    public var raise2: Double = 1.25
    public var raise3: Double = 0.75
    public var midWord1: Double = -0.35
    public var midWord2: Double = -0.5
    public var midWord3: Double = -0.5

    public static let raiseRange: ClosedRange<Double> = 0...2
    public static let midWordRange: ClosedRange<Double> = -8...(-0.25)

    public init() {}

    /// How much the word-start floor goes up at `wordsOnLine` words; nil past the early words.
    public func raise(wordsOnLine: Int) -> Float? {
        switch wordsOnLine {
        case 1: Float(raise1)
        case 2: Float(raise2)
        case 3: Float(raise3)
        default: nil
        }
    }

    /// The mid-word average floor at `wordsOnLine` words; nil past the early words.
    public func midWordFloor(wordsOnLine: Int) -> Float? {
        switch wordsOnLine {
        case 1: Float(midWord1)
        case 2: Float(midWord2)
        case 3: Float(midWord3)
        default: nil
        }
    }

    private enum CodingKeys: String, CodingKey { case raise1, raise2, raise3, midWord1, midWord2, midWord3 }

    /// Missing keys keep their defaults.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = EarlyLineTuning()
        raise1 = try c.decodeIfPresent(Double.self, forKey: .raise1) ?? d.raise1
        raise2 = try c.decodeIfPresent(Double.self, forKey: .raise2) ?? d.raise2
        raise3 = try c.decodeIfPresent(Double.self, forKey: .raise3) ?? d.raise3
        midWord1 = try c.decodeIfPresent(Double.self, forKey: .midWord1) ?? d.midWord1
        midWord2 = try c.decodeIfPresent(Double.self, forKey: .midWord2) ?? d.midWord2
        midWord3 = try c.decodeIfPresent(Double.self, forKey: .midWord3) ?? d.midWord3
    }
}
