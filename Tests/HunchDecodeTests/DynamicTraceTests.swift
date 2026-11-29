import Foundation
import Testing
import HunchCore
@testable import HunchDecode

/// Dynamic length's trace (`Candidate.dynamic`): why the suggestion stopped and whether it was cut back,
/// for the diagnostic console and the debug log.
@Suite struct DynamicTraceTests {
    private func run(_ script: [String: [(String, Float)]], start: Int?, threshold: Float = -0.5, ceiling: Int = 15,
                     room: Int? = nil, trim: Bool = false) throws -> Candidate {
        var c = DecodeConfig(minWords: 1, maxWords: 2, minMeanLogProb: -10, wordStartMinFirstLogProb: nil,
                             midWordMinMeanLogProb: nil, stopAtSentenceEnd: false, trimEnabled: trim)
        c.maxTokens = 48
        var d = DynamicLength(rule: .mean, threshold: threshold, ceiling: ceiling, ceilingChars: room)
        d.startWords = start
        c.dynamicLength = d
        return try #require(try GreedyConstrainedSearch().searchScored(in: FakeSession(script: makeScript(script)), requiredPrefix: [],
                                                                      config: c, bias: LearnedBias()) { _ in }.first).candidate
    }
    private let sure: [String: [(String, Float)]] = [
        "": [(" one", -0.1)], " one": [(" two", -0.1)], " one two": [(" three", -0.1)],
        " one two three": [(" four", -0.1)], " one two three four": [(" red", -0.1)],
    ]

    @Test func roomIsTheStop() throws {
        let c = try run(sure, start: 2, room: 12)
        let t = try #require(c.dynamic)
        #expect(t.stop == .room)
        #expect(t.roomCharacters == 12)
        #expect(t.generatedWords == 3)
        #expect(t.cutBackTo == nil)
    }

    @Test func ceilingIsTheStop() throws {
        let t = try #require(try run(sure, start: 2, ceiling: 3).dynamic)
        #expect(t.stop == .wordBudget)
        #expect(t.generatedWords == 3)
    }

    @Test func confidenceIsTheStop() throws {
        let fading: [String: [(String, Float)]] = [
            "": [(" one", -0.1)], " one": [(" two", -0.1)], " one two": [(" three", -2.5)], " one two three": [(" four", -0.1)],
        ]
        let t = try #require(try run(fading, start: 2).dynamic)
        #expect(t.stop == .confidenceStop)
        #expect(t.generatedWords == 2)
    }

    @Test func endOfTurnIsTheStop() throws {
        let t = try #require(try run(["": [(" one", -0.1)], " one": [(" two", -0.1)]], start: 1).dynamic)
        #expect(t.stop == .endOfGeneration)
    }

    @Test func cutBackIsRecorded() throws {
        let unsure: [String: [(String, Float)]] = [
            "": [(" one", -0.2)], " one": [(" two", -0.4)], " one two": [(" three", -2.0)], " one two three": [(" four", -2.0)],
        ]
        let c = try run(unsure, start: 4)
        #expect(c.text == " one two")
        let t = try #require(c.dynamic)
        #expect(t.generatedWords == 4)
        #expect(t.cutBackTo == 2)
        #expect(abs((t.keptMean ?? 0) - -0.3) < 0.01)
        #expect(t.logFields.contains("dynCutBack=2"))
    }

    @Test func fixedLengthHasNoTrace() throws {
        let c = DecodeConfig(minWords: 1, maxWords: 2, minMeanLogProb: -10, wordStartMinFirstLogProb: nil,
                             midWordMinMeanLogProb: nil, stopAtSentenceEnd: false, trimEnabled: false)
        let out = try #require(try GreedyConstrainedSearch().searchScored(in: FakeSession(script: makeScript(sure)), requiredPrefix: [],
                                                                         config: c, bias: LearnedBias()) { _ in }.first).candidate
        #expect(out.dynamic == nil)
        #expect(out.stop == .wordBudget)
    }

    @Test func logFieldsCarryNoText() throws {
        let t = try #require(try run(sure, start: 2, room: 12).dynamic)
        #expect(t.logFields == "dyn=start2,T-0.50,cap15,room12 dynWrote=3 dynMean=-0.10 dynStop=room")
        #expect(!t.logFields.contains("one"))
    }
}
