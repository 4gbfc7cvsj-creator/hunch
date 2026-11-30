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
    private func run(_ script: [String: [(String, Float)]], start: Int, threshold: Float, room: Int? = nil) throws -> String {
        var c = DecodeConfig(minWords: 1, maxWords: 2, minMeanLogProb: -10, wordStartMinFirstLogProb: nil,
                             midWordMinMeanLogProb: nil, stopAtSentenceEnd: false, trimEnabled: false)
        c.maxTokens = 48
        var d = DynamicLength(rule: .mean, threshold: threshold, ceiling: 15, ceilingChars: room)
        d.startWords = start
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
