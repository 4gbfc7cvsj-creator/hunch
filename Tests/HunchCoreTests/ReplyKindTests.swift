import Testing
@testable import HunchCore

@Suite struct ReplyKindTests {
    @Test func chancesReadTheLettersAndPickASureKind() {
        let texts = ["A", " B", "C.", "D", "E", "F", "hello"]
        let lp: [Float] = [-3, -0.2, -4, -5, -5, -3, -1]
        let c = ReplyKind.chances(logProbs: lp) { texts[$0] }!
        #expect(abs(c.values.reduce(0, +) - 1) < 1e-9)
        #expect(ReplyKind.sure(c) == .yesNo)
        #expect(ReplyKind.waitingChance(c) > 0.9)
        // Two kinds close together: no kind instructions.
        let even = ReplyKind.chances(logProbs: [-5, -0.7, -0.7, -9, -9, -9, -9]) { texts[$0] }!
        #expect(ReplyKind.sure(even) == nil)
        #expect(ReplyKind.chances(logProbs: [0]) { _ in "x" } == nil)
    }

    @Test func everyReplyKindHasInstructionsAndChoicesKeepLongOptions() {
        for k in ReplyKind.allCases where k != .nothing { #expect(k.instruction != nil) }
        let c = ReplyLengthCurve.standard
        #expect(c.forKind(.choice).endBonus(words: 8) == 0)
        #expect(c.forKind(.yesNo).endBonus(words: 8) > 0)
    }
}
