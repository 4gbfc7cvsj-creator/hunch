import Foundation
import HunchCore

/// Dictation cleaned up chunk by chunk while the user talks (live words on, cleanup on): two finished
/// sentences at a time go to the cleanup model, so at the end only the last few sentences are left.
/// Spec: `docs/features/dictation-live-words.md` (Chunked cleanup).
///
/// A chunk starts and ends at a `Place`: a phrase (the per-phrase Whisper texts, in order) and how far
/// into its text. A sentence often ends in the middle of a phrase, and then the phrase is split there.
public enum DictationChunks {
    /// A chunk goes once this many finished sentences wait in front of the one held back.
    public static let sentences = 2
    /// How much settled text the cleanup gets as read-only context.
    public static let readOnlyWords = 150

    /// A pause (seconds) that sounds like a sentence end, for perf.log's pause line only: how long a
    /// pause was doesn't decide where chunks end.
    public static let sentencePause = 0.8

    /// A place in the dictation: `offset` characters into phrase `phrase`'s text. The end of a phrase is
    /// the start of the next one (offset 0).
    public struct Place: Sendable, Equatable, Comparable {
        public var phrase: Int
        public var offset: Int

        public init(_ phrase: Int, _ offset: Int = 0) {
            self.phrase = phrase
            self.offset = offset
        }

        public static func < (a: Place, b: Place) -> Bool { (a.phrase, a.offset) < (b.phrase, b.offset) }
    }

    /// The next chunk to clean, or nil when there isn't enough yet (the user's rule, 2026-12-21). The
    /// newest finished sentence and the one still being said are always held back; once `sentences`
    /// finished ones wait in front of them, all of those go: sentences 1 and 2 when 3 is finished, 3 and
    /// 4 when 5 is. `phrases` are the Whisper texts of the phrases heard so far, in order.
    /// A period is a sentence end wherever Whisper puts it (the user, 2026-12-21: they're nearly always
    /// right). Earlier rules that doubted one before a lowercase word, or at the end of a phrase cut for
    /// length, held almost every chunk back: Whisper starts most phrases in lowercase.
    public static func next(phrases: [String], from: Place) -> Range<Place>? {
        let ends = sentenceEnds(phrases: phrases, from: from)
        guard ends.count > sentences else { return nil }
        return from..<ends[ends.count - 2]
    }

    /// Where each finished sentence after `from` ends. A bit with no words but fillers ("Um.") isn't a
    /// sentence: it goes with the next one.
    static func sentenceEnds(phrases: [String], from: Place) -> [Place] {
        var found: [Place] = []
        var open = ""  // the sentence so far
        for i in phrases.indices.dropFirst(from.phrase) {
            let chars = Array(phrases[i])
            var start = i == from.phrase ? from.offset : 0
            for end in sentenceEnds(in: phrases[i]) where end > start {
                open += String(chars[start..<end])
                start = end
                guard DictationText.droppingFillers(open).contains(where: \.isLetter) else { continue }
                let atPhraseEnd = !chars[end...].contains { $0.isLetter || $0.isNumber }
                found.append(atPhraseEnd ? Place(i + 1) : Place(i, end))
                open = ""
            }
            if start < chars.count { open += String(chars[start...]) }
            open += " "
        }
        return found
    }

    /// The text of `range`, its phrases (and parts of phrases) joined.
    static func text(phrases: [String], _ range: Range<Place>) -> String {
        let (from, to) = (range.lowerBound, range.upperBound)
        return LiveWords.joined(phrases.indices.filter { $0 >= from.phrase && $0 <= to.phrase }.map { i in
            let upTo = i == to.phrase ? phrases[i].prefix(to.offset) : phrases[i][...]
            return i == from.phrase ? String(upTo.dropFirst(from.offset)) : String(upTo)
        })
    }

    /// What it takes to have everything from `place` on: the rest of the phrase it splits, as Whisper
    /// heard that phrase (empty when `place` is a phrase's start), and the first whole phrase after it.
    /// The audio can only be cut between phrases, so a split phrase's rest is always its text.
    static func rest(from place: Place, phrases: [Int: String]) -> (heard: String, phrase: Int) {
        guard place.offset > 0 else { return ("", place.phrase) }
        let heard = (phrases[place.phrase] ?? "").dropFirst(place.offset)
        return (heard.trimmingCharacters(in: .whitespacesAndNewlines), place.phrase + 1)
    }

    /// perf.log's per-dictation pause line, to check the chunk rules against real speech: for each cut
    /// phrase its trailing pause in seconds (`cut` when it was cut for length or the pause isn't known),
    /// `S` when its text ends a sentence, `l` when it starts lowercase; then the pauses after
    /// sentence-ending phrases and after the others, and how many sentence ends had `sentencePause`.
    /// No words: safe for the log.
    public static func pauseReport(phrases: [Int: String], pauses: [Int: Double], count: Int) -> String {
        var each: [String] = []
        var endPauses: [Double] = []
        var midPauses: [Double] = []
        for i in 0..<count {
            let text = phrases[i] ?? ""
            let ends = endsSentence(text)
            var item = "\(i):" + (pauses[i].map { String(format: "%.2f", $0) } ?? "cut")
            if ends { item += "S" }
            if startsLowercase(text) { item += "l" }
            each.append(item)
            if let pause = pauses[i] { if ends { endPauses.append(pause) } else { midPauses.append(pause) } }
        }
        func list(_ xs: [Double]) -> String { xs.map { String(format: "%.2f", $0) }.joined(separator: ",") }
        let paused = endPauses.filter { $0 >= sentencePause }.count
        return "phrases=\(count) sentenceEnds=\(endPauses.count) endsPaused=\(paused) "
            + "endPauses=[\(list(endPauses))] midPauses=[\(list(midPauses))] each=\(each.joined(separator: " "))"
    }

    /// `text`'s first letter is lowercase, for perf.log's pause line only. Scripts without case (Chinese,
    /// Japanese) never are.
    public static func startsLowercase(_ text: String) -> Bool {
        guard let letter = text.first(where: \.isLetter) else { return false }
        return letter.isLowercase
    }

    /// A sentence in `text` opens with words that take something back ("Actually no,", "Scratch that",
    /// "Wait, eight, not six"). In the middle of a sentence they correct that sentence, and don't count.
    public static func opensWithCorrection(_ text: String) -> Bool {
        text.range(of: correctionOpening, options: [.regularExpression, .caseInsensitive]) != nil
    }
    private static let correctionOpening = #"(?:^|[.!?…。！？\n])\s*(?:"#
        + #"(?:oh,? |um,? |uh,? )?(?:actually,? (?:no|wait|make that|change that)|no,? (?:wait|sorry|actually|make that|scratch that)"#
        + #"|wait,? (?:no|sorry|actually|make that)|wait,? [^.!?]*\bnot\b|sorry,? (?:no|i mean|i meant|make that|not)|scratch that|strike that"#
        + #"|make that|i meant|correction(?=[:,])|let me rephrase)\b"#
        + #"|(?:等等,?，?)?(?:不對|不对|說錯了|说错了|我是說|我是说))"#

    /// Words in `text`, as the thresholds count them (Chinese and Japanese split by the system).
    public static func wordCount(_ text: String) -> Int {
        DictationText.tokens(text).count
    }

    static let enders: Set<Character> = [".", "?", "!", "。", "？", "！", "．"]
    static let closers: Set<Character> = ["\"", "'", "”", "’", ")", "]", "」", "』", "）"]

    /// `text` ends a sentence: its last mark (past closing quotes and brackets) is a full stop, question
    /// or exclamation mark. An ellipsis is a voice trailing off, not an end.
    public static func endsSentence(_ text: String) -> Bool {
        var t = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
        while let c = t.last, closers.contains(c) { t = t.dropLast() }
        guard let c = t.last, enders.contains(c) else { return false }
        if c == "." && t.hasSuffix("..") { return false }
        return true
    }

    /// How many sentences `text` ends (`sentenceEnds(in:)`).
    public static func sentenceCount(_ text: String) -> Int { sentenceEnds(in: text).count }

    /// Where sentences end in `text` (character offsets, past closing quotes and brackets): each run of
    /// sentence marks followed by a space, the end, or (for the CJK marks) anything. Ellipses don't count,
    /// nor does the period of an abbreviation or initial ("Dr. Morgan", "9 a.m.").
    static func sentenceEnds(in text: String) -> [Int] {
        let chars = Array(text)
        var ends: [Int] = []
        var i = 0
        while i < chars.count {
            guard enders.contains(chars[i]) else { i += 1; continue }
            var j = i
            while j < chars.count, enders.contains(chars[j]) { j += 1 }
            let run = chars[i..<j]
            let ellipsis = run.count >= 2 && run.allSatisfy { $0 == "." }
            var k = j
            while k < chars.count, closers.contains(chars[k]) { k += 1 }
            let cjk = run.contains { "。？！．".contains($0) }
            if !ellipsis, k == chars.count || chars[k].isWhitespace || cjk,
               !(run.elementsEqual(".") && endsInAbbreviation(chars[..<i])) { ends.append(k) }
            i = max(j, k)
        }
        return ends
    }

    /// The last word of `chars` is written with a period of its own.
    private static func endsInAbbreviation(_ chars: ArraySlice<Character>) -> Bool {
        let start = chars.lastIndex(where: \.isWhitespace).map { $0 + 1 } ?? chars.startIndex
        let word = String(chars[start...]).drop { !$0.isLetter }
        if word.count == 1, let letter = word.first { return letter.isLetter && letter.isASCII && letter != "I" }
        let inner = word.split(separator: ".", omittingEmptySubsequences: false)
        return inner.count > 1 && inner.allSatisfy { $0.count == 1 }
            || CapitalFix.abbreviations.contains(word.lowercased())
    }

    /// The read-only context for a chunk's cleanup: the end of the settled text, its last `words`
    /// words, and at most `words` × 8 characters (`words` × 2 with Chinese or Japanese in it, which has
    /// no spaces to count words by).
    public static func readOnly(_ settled: [String], words: Int = readOnlyWords) -> String? {
        let text = join(settled)
        let pieces = text.split(whereSeparator: \.isWhitespace)
        guard !pieces.isEmpty else { return nil }
        var out = pieces.count > words ? text[pieces[pieces.count - words].startIndex...] : text[...]
        let maxCharacters = text.contains(where: DictationText.isCJK) ? words * 2 : words * 8
        if out.count > maxCharacters { out = out.suffix(maxCharacters) }
        return String(out).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Cleaned chunks joined into one text: a space between them, none between Chinese or Japanese
    /// (a chunk ending in a CJK mark or character, the next starting with one). Line breaks at a part's
    /// edge (`DictationText.keepingBreaks`) go between the two instead; at the outer edges they go
    /// only with `keepsEdges`.
    public static func join(_ parts: [String], keepsEdges: Bool = false) -> String {
        var out = ""
        var pending = 0  // line breaks waiting for the next part
        for part in parts {
            let p = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !p.isEmpty else { continue }
            let lead = part.prefix(while: \.isWhitespace).filter(\.isNewline).count
            let breaks = String(repeating: "\n", count: min(2, max(pending, lead)))
            pending = part.reversed().prefix(while: \.isWhitespace).filter(\.isNewline).count
            if out.isEmpty {
                if keepsEdges { out = breaks }
            } else if !breaks.isEmpty {
                out += breaks
            } else if let last = out.last, let first = p.first {
                let tight = (DictationText.isCJK(last) || "。？！，、".contains(last)) && DictationText.isCJK(first)
                if !tight { out += " " }
            }
            out += p
        }
        if keepsEdges, !out.isEmpty { out += String(repeating: "\n", count: min(2, pending)) }
        return out
    }
}

/// One run's chunks: the ones cleaned (settled) and the one at the model now. Settled chunks always
/// start at the beginning and follow each other with no gap, also inside a phrase; only one chunk is at the model at a time.
public struct DictationChunkLedger: Sendable, Equatable {
    public struct Chunk: Sendable, Equatable {
        public var range: Range<DictationChunks.Place>
        /// Whisper's text of it.
        public var raw: String
        /// The cleanup's text, once settled.
        public var cleaned: String?

        public init(range: Range<DictationChunks.Place>, raw: String, cleaned: String? = nil) {
            self.range = range
            self.raw = raw
            self.cleaned = cleaned
        }
    }

    public private(set) var settled: [Chunk] = []
    public private(set) var inFlight: Chunk?
    /// Chunks the cleanup refused (drift, timeout, error). After `maxFailures`, the run stops chunking
    /// and everything left goes to the final pass.
    public private(set) var failures = 0
    public static let maxFailures = 2
    /// Where the chunk that just failed ended: the next one has to reach further.
    private var failedEnd: DictationChunks.Place?

    public init() {}

    /// Where the text not in a chunk starts.
    public var next: DictationChunks.Place {
        inFlight?.range.upperBound ?? settled.last?.range.upperBound ?? DictationChunks.Place(0)
    }
    public var isStopped: Bool { failures >= Self.maxFailures }

    /// Starts the next chunk when enough finished sentences are waiting (`DictationChunks.next`); nil
    /// while one is at the model, after too many failures, or when there isn't enough. After a failure
    /// it waits for another sentence: the same text would likely fail the same way.
    public mutating func take(phrases: [String]) -> Chunk? {
        guard inFlight == nil, !isStopped,
              let range = DictationChunks.next(phrases: phrases, from: next)
        else { return nil }
        if let failedEnd, range.upperBound <= failedEnd { return nil }
        let chunk = Chunk(range: range, raw: DictationChunks.text(phrases: phrases, range))
        inFlight = chunk
        return chunk
    }

    /// The chunk at the model came back clean.
    public mutating func settle(_ cleaned: String) {
        guard var chunk = inFlight else { return }
        chunk.cleaned = cleaned
        settled.append(chunk)
        inFlight = nil
        failedEnd = nil
    }

    /// The chunk at the model failed: its sentences wait for the next chunk (or the final pass).
    public mutating func fail() {
        guard let chunk = inFlight else { return }
        failedEnd = chunk.range.upperBound
        inFlight = nil
        failures += 1
    }

    /// The chunk at the model was cancelled (the user stopped): its sentences go to the final pass.
    public mutating func drop() {
        inFlight = nil
    }

    /// The settled chunks' cleaned texts, in order.
    public var settledTexts: [String] { settled.map { $0.cleaned ?? $0.raw } }

    /// What the final pass does at stop: every settled chunk but the last is kept as it is, and the last
    /// one is redone with everything after it, so a late "scratch that" can still reach one chunk back
    /// (nothing settled: the whole dictation, as without chunks). When the last chunk starts inside a
    /// phrase, the rest of that phrase comes from its own Whisper text (`heard`) and Whisper hears the
    /// audio again from the next phrase on: from the split phrase's start, it would hear words that are
    /// already in the kept text once more. `phrases` are the Whisper texts by phrase number.
    public func finalPlan(phrases: [Int: String]) -> FinalPlan {
        guard let last = settled.last else { return FinalPlan(kept: [], redoFrom: 0) }
        let rest = DictationChunks.rest(from: last.range.lowerBound, phrases: phrases)
        return FinalPlan(kept: settled.dropLast().map { $0.cleaned ?? $0.raw }, heard: rest.heard,
                         redoFrom: rest.phrase)
    }

    /// Everything after the last settled chunk: the rest of the phrase it split, as heard, and the
    /// phrase whose audio goes on from there.
    public func afterSettled(phrases: [Int: String]) -> (heard: String, phrase: Int) {
        DictationChunks.rest(from: settled.last?.range.upperBound ?? DictationChunks.Place(0), phrases: phrases)
    }

    /// Light and Standard skip the full final pass once chunks have settled: only the words after the
    /// last settled chunk are cleaned. Thorough (Standard's rules) and Polished keep the full final pass
    /// (a late "scratch that" can still reach one chunk back; Polished may rephrase across its edge).
    public static func endsWithTailOnly(_ preset: DictationPreset) -> Bool {
        switch preset {
        case .light, .standard: true
        case .thorough, .polished: false
        }
    }

    /// The tail-only end (`endsWithTailOnly`): every settled chunk kept as cleaned, and the words after
    /// the last one, from the rest of a phrase it split on. `phrases` are the phrase Whisper texts that arrived (by phrase number), `phraseCount`
    /// how many phrases were cut. nil with nothing settled.
    public func tailPlan(phrases: [Int: String], phraseCount: Int) -> TailPlan? {
        guard !settled.isEmpty else { return nil }
        let rest = afterSettled(phrases: phrases)
        var heard = rest.heard.isEmpty ? [] : [rest.heard]
        var next = rest.phrase
        while next < phraseCount, let text = phrases[next] {
            heard.append(text)
            next += 1
        }
        return TailPlan(kept: settledTexts, heard: heard, transcribeFrom: next, phraseCount: phraseCount)
    }

    /// A correction that opens a sentence ("Actually no, make that Tuesday") may be about a sentence already
    /// settled, which the tail-only end can't change. What to keep and what to clean instead, given the tail
    /// as heard: Whisper's text of up to `reachBack` chunks before each such sentence goes to the cleanup
    /// again, in front of the tail. Never more than `maxRedo` chunks from the end, so the end stays quick.
    /// nil without such a correction.
    public func reachingBack(tail: [String]) -> (kept: [String], heard: [String])? {
        let n = settled.count
        guard n > 0 else { return nil }
        let first = max(0, n - Self.maxRedo)
        var from = n
        if DictationChunks.opensWithCorrection(LiveWords.joined(tail)) { from = max(first, n - Self.reachBack) }
        for j in first..<n where DictationChunks.opensWithCorrection(settled[j].raw) {
            from = min(from, max(first, j - Self.reachBack))
        }
        guard from < n else { return nil }
        return (Array(settledTexts[..<from]), settled[from...].map(\.raw) + tail)
    }
    public static let reachBack = 2
    public static let maxRedo = 4

    public struct TailPlan: Sendable, Equatable {
        /// The settled chunks' cleaned texts, kept as they are.
        public var kept: [String]
        /// The phrase texts after the last settled chunk, in order, up to the first one missing.
        public var heard: [String]
        /// The phrase from whose audio on Whisper still has to hear the rest: the first phrase whose text
        /// didn't arrive, or `phraseCount` for only the speech after the last cut (never cut into a phrase).
        public var transcribeFrom: Int
        public var phraseCount: Int

        /// Every cut phrase's text arrived: only the speech after the last cut is left to hear.
        public var onlyUncutLeft: Bool { transcribeFrom >= phraseCount }

        public init(kept: [String], heard: [String], transcribeFrom: Int, phraseCount: Int) {
            self.kept = kept
            self.heard = heard
            self.transcribeFrom = transcribeFrom
            self.phraseCount = phraseCount
        }
    }

    public struct FinalPlan: Sendable, Equatable {
        public var kept: [String]
        /// Text to redo that comes before `redoFrom`'s audio: the rest of a split phrase, or empty.
        public var heard: String
        /// The phrase from whose audio on Whisper hears it all again (the phrase count: only the speech
        /// after the last cut).
        public var redoFrom: Int

        public init(kept: [String], heard: String = "", redoFrom: Int) {
            self.kept = kept
            self.heard = heard
            self.redoFrom = redoFrom
        }
    }
}
