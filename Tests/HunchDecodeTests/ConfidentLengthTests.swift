import Foundation
import HunchCore
import Testing
@testable import HunchDecode

/// Long when confident (`DecodeConfig.confidentMaxWords`): past `maxWords`, words keep coming only while
/// the mean log-prob stays at or above `confidentMeanLogProb`.
@Suite struct ConfidentLengthTests {
    private func cfg(_ extended: Int?, mean: Float = -0.5) -> DecodeConfig {
        var c = DecodeConfig(minWords: 1, maxWords: 2, minMeanLogProb: -10, wordStartMinFirstLogProb: nil,
                             midWordMinMeanLogProb: nil, stopAtSentenceEnd: false, trimEnabled: false)
        c.confidentMaxWords = extended
        c.confidentMeanLogProb = mean
        return c
    }

    private func text(_ script: [String: [(String, Float)]], _ config: DecodeConfig) throws -> String {
        try #require(try GreedyConstrainedSearch().searchScored(in: FakeSession(script: makeScript(script)), requiredPrefix: [],
                                                               config: config, bias: LearnedBias()) { _ in }.first).candidate.text
    }

    private let sure: [String: [(String, Float)]] = [
        "": [(" one", -0.1)], " one": [(" two", -0.1)], " one two": [(" three", -0.1)],
        " one two three": [(" four", -0.2)], " one two three four": [(" red", -0.1)],
    ]

    @Test func offKeepsTheWordLimit() throws {
        #expect(try text(sure, cfg(nil)) == " one two")
    }

    @Test func confidentTextRunsOnToTheLongerLimit() throws {
        #expect(try text(sure, cfg(4)) == " one two three four")
    }

    @Test func unsureTextStopsAtTheWordLimit() throws {
        let unsure: [String: [(String, Float)]] = [
            "": [(" one", -0.9)], " one": [(" two", -0.8)], " one two": [(" three", -0.4)], " one two three": [(" four", -0.3)],
        ]
        #expect(try text(unsure, cfg(4)) == " one two")
    }
}

/// Dynamic length (`DecodeConfig.dynamicLength`): each word past the first needs the confidence rule.
@Suite struct DynamicLengthTests {
    private func cfg(_ dynamic: DynamicLength) -> DecodeConfig {
        var c = DecodeConfig(minWords: 1, maxWords: 2, minMeanLogProb: -10, wordStartMinFirstLogProb: nil,
                             midWordMinMeanLogProb: nil, stopAtSentenceEnd: false, trimEnabled: false)
        c.maxTokens = 48
        c.dynamicLength = dynamic
        return c
    }

    private func text(_ script: [String: [(String, Float)]], _ config: DecodeConfig) throws -> String {
        try #require(try GreedyConstrainedSearch().searchScored(in: FakeSession(script: makeScript(script)), requiredPrefix: [],
                                                               config: config, bias: LearnedBias()) { _ in }.first).candidate.text
    }

    private let sure: [String: [(String, Float)]] = [
        "": [(" one", -0.1)], " one": [(" two", -0.1)], " one two": [(" three", -0.1)],
        " one two three": [(" four", -0.2)], " one two three four": [(" red", -0.1)],
    ]

    @Test func confidentTextRunsToTheCeiling() throws {
        #expect(try text(sure, cfg(DynamicLength(rule: .mean, threshold: -0.5, ceiling: 3))) == " one two three")
        #expect(try text(sure, cfg(DynamicLength(rule: .mean, threshold: -0.5, ceiling: 15))) == " one two three four red")
    }

    @Test func unsureTextKeepsOneWord() throws {
        let unsure: [String: [(String, Float)]] = ["": [(" one", -0.9)], " one": [(" two", -0.9)]]
        #expect(try text(unsure, cfg(DynamicLength(rule: .mean, threshold: -0.5))) == " one")
    }

    @Test func wordRuleStopsAtASuddenDrop() throws {
        let drop: [String: [(String, Float)]] = [
            "": [(" one", -0.05)], " one": [(" two", -0.05)], " one two": [(" three", -1.2)], " one two three": [(" four", -0.05)],
        ]
        // The mean (-0.43) still passes -0.5; the newest word alone fails.
        #expect(try text(drop, cfg(DynamicLength(rule: .mean, threshold: -0.5))) == " one two three four")
        #expect(try text(drop, cfg(DynamicLength(rule: .word, threshold: -1.0))) == " one two")
    }

    @Test func aWordIsNeverCutPartway() throws {
        let split: [String: [(String, Float)]] = [
            "": [(" one", -0.1)], " one": [(" hea", -0.1)], " one hea": [("ring", -3.0)], " one hearing": [(" three", -3.0)],
        ]
        #expect(try text(split, cfg(DynamicLength(rule: .word, threshold: -1.0))) == " one hearing")
    }

    @Test func budgetStopsPastTheFreeWords() throws {
        #expect(try text(sure, cfg(DynamicLength(rule: .mean, threshold: -0.5, budgetMs: 0, freeWords: 2))) == " one two")
    }

    @Test func oldSettingsDecodeWithoutIt() throws {
        let decoded = try JSONDecoder().decode(DecodeConfig.self, from: Data(#"{"maxWords": 4}"#.utf8))
        #expect(decoded.dynamicLength == nil)
    }
}

@Suite struct DynamicRoomTests {
    @Test func noNewWordPastTheRoom() throws {
        var c = DecodeConfig(minWords: 1, maxWords: 2, minMeanLogProb: -10, wordStartMinFirstLogProb: nil,
                             midWordMinMeanLogProb: nil, stopAtSentenceEnd: false, trimEnabled: false)
        c.maxTokens = 48
        c.dynamicLength = DynamicLength(rule: .mean, threshold: -0.5, ceilingChars: 7)
        let sure: [String: [(String, Float)]] = [
            "": [(" one", -0.1)], " one": [(" two", -0.1)], " one two": [(" three", -0.1)], " one two three": [(" four", -0.1)],
        ]
        let out = try #require(try GreedyConstrainedSearch().searchScored(in: FakeSession(script: makeScript(sure)), requiredPrefix: [],
                                                                         config: c, bias: LearnedBias()) { _ in }.first).candidate.text
        #expect(out == " one two")
    }
}

/// Dynamic length v2: start length first, then extend while the mean holds, or cut back to one word.
@Suite struct DynamicStartTests {
    private func run(_ script: [String: [(String, Float)]], start: Int, threshold: Float, room: Int? = nil,
                     rise: (to: Float, by: Int)? = nil) throws -> String {
        var c = DecodeConfig(minWords: 1, maxWords: 2, minMeanLogProb: -10, wordStartMinFirstLogProb: nil,
                             midWordMinMeanLogProb: nil, stopAtSentenceEnd: false, trimEnabled: false)
        c.maxTokens = 48
        var d = DynamicLength(rule: .mean, threshold: threshold, ceiling: 15, ceilingChars: room)
        d.startWords = start
        d.riseTo = rise?.to
        d.riseBy = rise?.by
        c.dynamicLength = d
        return try #require(try GreedyConstrainedSearch().searchScored(in: FakeSession(script: makeScript(script)), requiredPrefix: [],
                                                                      config: c, bias: LearnedBias()) { _ in }.first).candidate.text
    }
    private let sure: [String: [(String, Float)]] = [
        "": [(" one", -0.1)], " one": [(" two", -0.1)], " one two": [(" three", -0.1)],
        " one two three": [(" four", -0.1)], " one two three four": [(" red", -0.1)], " one two three four red": [(" apple", -0.1)],
    ]
    @Test func confidentStartExtends() throws {
        #expect(try run(sure, start: 2, threshold: -0.5) == " one two three four red apple")
    }
    // MARK: rising floor (2026-12-04)

    private let steady: [String: [(String, Float)]] = [
        "": [(" one", -0.3)], " one": [(" two", -0.3)], " one two": [(" three", -0.3)],
        " one two three": [(" four", -0.3)], " one two three four": [(" red", -0.3)],
    ]
    @Test func flatThresholdLetsSteadyTextRun() throws {
        #expect(try run(steady, start: 2, threshold: -0.5) == " one two three four red")
    }
    @Test func risingFloorStopsSteadyTextOnceTheBarPassesIt() throws {
        // Bar −0.5 through word 2, −0.35 for word 3, −0.2 from word 4: the mean of −0.3 passes word 3 only.
        #expect(try run(steady, start: 2, threshold: -0.5, rise: (-0.2, 4)) == " one two three")
    }
    @Test func risingFloorLetsVerySureTextRunOn() throws {
        #expect(try run(sure, start: 2, threshold: -0.5, rise: (-0.2, 4)) == " one two three four red apple")
    }
    @Test func extendBarRisesThenHolds() {
        let app = DynamicLength.app
        #expect(app.extendBar(forWord: 7) == -0.9)
        #expect(abs(app.extendBar(forWord: 8) - (-0.9 + 0.4 / 3)) < 0.0001)
        #expect(abs(app.extendBar(forWord: 10) - (-0.5)) < 0.0001)
        #expect(abs(app.extendBar(forWord: 15) - (-0.5)) < 0.0001)
        var flat = app
        flat.riseTo = nil
        #expect(flat.extendBar(forWord: 12) == -0.9)
    }
    @Test func roomStopsTheExtension() throws {
        #expect(try run(sure, start: 2, threshold: -0.5, room: 12) == " one two three")
    }
    @Test func unsureStartIsCutBack() throws {
        let unsure: [String: [(String, Float)]] = [
            "": [(" one", -0.2)], " one": [(" two", -0.4)], " one two": [(" three", -2.0)], " one two three": [(" four", -2.0)],
        ]
        // Start 4 words, mean -1.15 < -0.5: cut to " one two" (mean -0.3).
        #expect(try run(unsure, start: 4, threshold: -0.5) == " one two")
    }
    @Test func cutBackKeepsOneWord() throws {
        let low: [String: [(String, Float)]] = ["": [(" one", -3.0)], " one": [(" two", -3.0)]]
        #expect(try run(low, start: 2, threshold: -0.5) == " one")
    }
    @Test func sentenceEndDoesNotStopIt() throws {
        let s: [String: [(String, Float)]] = ["": [(" ok", -0.1)], " ok": [(".", -0.1)], " ok.": [(" Then", -0.1)], " ok. Then": [(" red", -0.1)]]
        #expect(try run(s, start: 1, threshold: -0.5) == " ok. Then red")
    }

    // MARK: cutBack on raw spans

    @Test func cutBackNeverSplitsACharacter() throws {
        // "ok 好": 好 (E5 A5 BD) comes in two tokens, the first ending inside it.
        let text = "ok \u{597D}"
        #expect(Array(text.utf8).count == 6)
        let spans = [TokenSpan(byteCount: 2, logProb: 0), TokenSpan(byteCount: 3, logProb: -5),
                     TokenSpan(byteCount: 1, logProb: -5)]
        let r = try #require(ConfidenceTrim.cutBack(text: text, spans: spans, threshold: -1))
        #expect(r.text == "ok")
        #expect(!r.text.contains("\u{FFFD}"))
        #expect(r.spans.count == 1)
    }

    @Test func cutBackWithNonFiniteScores() {
        let text = " one two three"
        let spans = [TokenSpan(byteCount: 4, logProb: -0.1), TokenSpan(byteCount: 4, logProb: -0.1),
                     TokenSpan(byteCount: 6, logProb: -Float.infinity)]
        // -inf: the word that scored it goes; the rest stays.
        #expect(ConfidenceTrim.cutBack(text: text, spans: spans, threshold: -0.5)?.text == " one two")
        let allInf = spans.map { TokenSpan(byteCount: $0.byteCount, logProb: -Float.infinity) }
        #expect(ConfidenceTrim.cutBack(text: text, spans: allInf, threshold: -0.5)?.text == " one")
        // NaN: no comparison holds, so nothing is cut.
        let nan = [spans[0], spans[1], TokenSpan(byteCount: 6, logProb: .nan)]
        #expect(ConfidenceTrim.cutBack(text: text, spans: nan, threshold: -0.5) == nil)
    }
}

/// Dynamic length's word minimum (crunch job 54): the cut-back (v2) and the v1 rule leave at least
/// `minWords` words, except after a sentence end, past the room, or when the text is shorter.
@Suite struct DynamicMinWordsTests {
    private func spans(_ text: String, _ scores: [Float]) -> [TokenSpan] {
        // One token per space-led word.
        let words = text.split(separator: " ", omittingEmptySubsequences: true)
        return zip(words, scores).map { TokenSpan(byteCount: $0.0.utf8.count + 1, logProb: $0.1) }
    }

    @Test func cutBackKeepsTwoWords() {
        let text = " one two three"
        let s = spans(text, [-3, -3, -3])
        #expect(ConfidenceTrim.cutBack(text: text, spans: s, threshold: -0.5)?.text == " one")
        #expect(ConfidenceTrim.cutBack(text: text, spans: s, threshold: -0.5, minWords: 2)?.text == " one two")
    }

    @Test func twoWordTextIsNotCutAtMinimumTwo() {
        let text = " one two"
        #expect(ConfidenceTrim.cutBack(text: text, spans: spans(text, [-3, -3]), threshold: -0.5, minWords: 2) == nil)
    }

    @Test func oneWordTextStaysOneWord() {
        let text = " one"
        #expect(ConfidenceTrim.cutBack(text: text, spans: spans(text, [-3]), threshold: -0.5, minWords: 2) == nil)
    }

    @Test func sentenceEndAllowsOneWord() {
        let text = " ok. Then red"
        let s = spans(text, [-3, -3, -3])
        #expect(ConfidenceTrim.cutBack(text: text, spans: s, threshold: -0.5, minWords: 2)?.text == " ok.")
        let full = " 好。然後"
        let cjk = [TokenSpan(byteCount: 7, logProb: -3), TokenSpan(byteCount: 6, logProb: -3)]
        #expect(Array(full.utf8).count == 13)
        // CJK counts one word per 3 characters, so "好。然後" is 2 words with no space between.
        #expect(ConfidenceTrim.cutBack(text: full, spans: cjk, threshold: -0.5, minWords: 2) == nil
                || ConfidenceTrim.cutBack(text: full, spans: cjk, threshold: -0.5, minWords: 2)?.text == " 好。")
    }

    @Test func midWordFinishGoesPastASentenceEnd() {
        // Finishing "co|": "mplete." ends a sentence, but a half-typed word's finish still gets its 2nd word.
        let text = "mplete. Then red"
        let s = [TokenSpan(byteCount: 7, logProb: -3), TokenSpan(byteCount: 5, logProb: -3), TokenSpan(byteCount: 4, logProb: -3)]
        #expect(ConfidenceTrim.cutBack(text: text, spans: s, threshold: -0.5, minWords: 2)?.text == "mplete.")
        #expect(ConfidenceTrim.cutBack(text: text, spans: s, threshold: -0.5, minWords: 2, midWord: true)?.text == "mplete. Then")
        // A whole word that ends a sentence still stays alone.
        #expect(ConfidenceTrim.cutBack(text: " ok. Then red", spans: spans(" ok. Then red", [-3, -3, -3]), threshold: -0.5,
                                       minWords: 2, midWord: false)?.text == " ok.")
    }

    @Test func searchMidWordKeepsTheNextSentenceWord() throws {
        var c = DecodeConfig(minWords: 1, maxWords: 2, minMeanLogProb: -10, wordStartMinFirstLogProb: nil,
                             midWordMinMeanLogProb: nil, stopAtSentenceEnd: false, trimEnabled: false)
        c.maxTokens = 48
        var d = DynamicLength(rule: .mean, threshold: -0.5, ceiling: 15)
        d.startWords = 4
        d.minWords = 2
        c.dynamicLength = d
        let low: [String: [(String, Float)]] = [
            "": [(" hearing", -3.0)], " hearing": [(".", -3.0)], " hearing.": [(" Then", -3.0)],
            " hearing. Then": [(" red", -3.0)], " hearing. Then red": [(" one", -3.0)],
        ]
        let out = try #require(try GreedyConstrainedSearch().searchScored(in: FakeSession(script: makeScript(low)),
                                                                         requiredPrefix: Array(" hea".utf8),
                                                                         config: c, bias: LearnedBias()) { _ in }.first).candidate.text
        #expect(out == "ring. Then")
    }

    @Test func roomAllowsOneWord() {
        let text = " one twelve three"
        let s = spans(text, [-3, -3, -3])
        // "one twelve" is 10 characters: fits a room of 10, not of 9.
        #expect(ConfidenceTrim.cutBack(text: text, spans: s, threshold: -0.5, minWords: 2, room: 10)?.text == " one twelve")
        #expect(ConfidenceTrim.cutBack(text: text, spans: s, threshold: -0.5, minWords: 2, room: 9)?.text == " one")
    }

    @Test func midWordFinishCountsAsWordOne() {
        // Finishing "hel|lo": "lo" is word 1, so the minimum keeps "lo world".
        let text = "lo world again"
        let s = [TokenSpan(byteCount: 2, logProb: -3), TokenSpan(byteCount: 6, logProb: -3), TokenSpan(byteCount: 6, logProb: -3)]
        #expect(ConfidenceTrim.cutBack(text: text, spans: s, threshold: -0.5, minWords: 2)?.text == "lo world")
    }

    @Test func searchKeepsTwoWordsWhenUnsure() throws {
        var c = DecodeConfig(minWords: 1, maxWords: 2, minMeanLogProb: -10, wordStartMinFirstLogProb: nil,
                             midWordMinMeanLogProb: nil, stopAtSentenceEnd: false, trimEnabled: false)
        c.maxTokens = 48
        var d = DynamicLength(rule: .mean, threshold: -0.5, ceiling: 15)
        d.startWords = 4
        d.minWords = 2
        c.dynamicLength = d
        let low: [String: [(String, Float)]] = [
            "": [(" one", -3.0)], " one": [(" two", -3.0)], " one two": [(" three", -3.0)], " one two three": [(" four", -3.0)],
        ]
        let out = try #require(try GreedyConstrainedSearch().searchScored(in: FakeSession(script: makeScript(low)), requiredPrefix: [],
                                                                         config: c, bias: LearnedBias()) { _ in }.first).candidate.text
        #expect(out == " one two")
    }

    @Test func v1RuleGivesTheSecondWordFree() throws {
        var c = DecodeConfig(minWords: 1, maxWords: 2, minMeanLogProb: -10, wordStartMinFirstLogProb: nil,
                             midWordMinMeanLogProb: nil, stopAtSentenceEnd: false, trimEnabled: false)
        c.maxTokens = 48
        var d = DynamicLength(rule: .mean, threshold: -0.5)
        d.minWords = 2
        c.dynamicLength = d
        let unsure: [String: [(String, Float)]] = ["": [(" one", -0.9)], " one": [(" two", -0.9)], " one two": [(" three", -0.9)]]
        let out = try #require(try GreedyConstrainedSearch().searchScored(in: FakeSession(script: makeScript(unsure)), requiredPrefix: [],
                                                                         config: c, bias: LearnedBias()) { _ in }.first).candidate.text
        #expect(out == " one two")
    }

    @Test func oldSettingsDecodeWithoutMinWords() throws {
        let json = #"{"rule":"mean","threshold":-0.9,"ceiling":15,"freeWords":4,"startWords":7}"#
        let d = try JSONDecoder().decode(DynamicLength.self, from: Data(json.utf8))
        #expect(d.minWords == nil)
        #expect(d.riseTo == nil && d.extendBar(forWord: 12) == -0.9)
        #expect(DynamicLength.app.minWords == DynamicLength.appMinWords)
    }
}
