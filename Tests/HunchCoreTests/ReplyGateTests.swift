import Foundation
import Testing
@testable import HunchCore

@Suite struct ReplyGateTests {
    @Test func yesChanceComparesYesWithNoAcrossCaseAndSpaces() {
        let tokens = ["yes", " Yes", "no", "No", "maybe"]
        let lp: [Float] = [log(0.3), log(0.3), log(0.1), log(0.1), log(0.2)]
        let chance = ReplyGate.yesChance(logProbs: lp) { tokens[$0] }
        #expect(abs(chance - 0.75) < 1e-6)
    }

    @Test func yesChanceIsEvenWithoutEitherWord() {
        #expect(ReplyGate.yesChance(logProbs: [0, -1]) { ["a", "b"][$0] } == 0.5)
    }

    @Test func promptKeepsTheScreenTailAsContentInsideOneUserTurn() {
        let markers = ChatMarkers(userOpen: "<u>", turnClose: "</t>", assistantOpen: "<a>")
        let screen = String(repeating: "x", count: ReplyGate.screenCharacters + 50) + "Them: lunch?"
        let segments = ReplyGate.segments(screen: screen, markers: markers)
        #expect(segments.first?.text.hasPrefix("<u>") == true)
        #expect(segments[1].kind == .content)
        #expect(segments[1].text.count == ReplyGate.screenCharacters)
        #expect(segments[1].text.hasSuffix("Them: lunch?"))
        #expect(segments.last?.text == "</t><a>")
    }

    @Test func onByDefaultWithATenPercentFloor() {
        let d = UserDefaults.standard
        let old = (d.object(forKey: "HunchReplyGate"), d.object(forKey: "HunchReplyGateFloor"))
        d.removeObject(forKey: "HunchReplyGate"); d.removeObject(forKey: "HunchReplyGateFloor")
        defer { d.set(old.0, forKey: "HunchReplyGate"); d.set(old.1, forKey: "HunchReplyGateFloor") }
        #expect(ReplyGate.enabled)
        #expect(ReplyGate.floor == 0.1)
    }
}
