import Testing
@testable import HunchCore

/// A finished suggestion on its way to the ghost (`ResultShaping`).
struct ResultShapingTests {
    private let rn = ShorthandProfile(forms: ["rn": .init(written: "rn", uses: 5)], cap: 1)

    @Test func continuesWordOnlyInsideAWord() {
        #expect(ResultShaping.continuesWord(before: "I'll do it rig"))
        #expect(ResultShaping.continuesWord(before: "room 4"))
        #expect(!ResultShaping.continuesWord(before: "I'll do it "))
        #expect(!ResultShaping.continuesWord(before: "done."))
        #expect(!ResultShaping.continuesWord(before: ""))
    }

    @Test func shorthandIsSwappedIntoTheText() {
        let r = ResultShaping.finalText("I'll get it right now", profile: rn, continuesWord: false)
        #expect(r.text == "I'll get it rn")
        #expect(r.swaps.count == 1)
    }

    @Test func noProfileOrNoTextLeavesItAlone() {
        #expect(ResultShaping.finalText("right now", profile: .empty, continuesWord: false).text == "right now")
        #expect(ResultShaping.finalText("right now", profile: .empty, continuesWord: false).swaps.isEmpty)
        #expect(ResultShaping.finalText(nil, profile: rn, continuesWord: false).text == nil)
    }

    @Test func displayedWhenTheGhostShowsTheEnd() {
        #expect(ResultShaping.displayed("see you tomorrow", ghostRemaining: "see you tomorrow"))
        // Late: the user typed "see you" meanwhile; the ghost shows the rest.
        #expect(ResultShaping.displayed("see you tomorrow", ghostRemaining: " tomorrow"))
        #expect(!ResultShaping.displayed("see you tomorrow", ghostRemaining: "later"))
        #expect(!ResultShaping.displayed("see you tomorrow", ghostRemaining: ""))
        #expect(!ResultShaping.displayed("see you tomorrow", ghostRemaining: nil))
        #expect(!ResultShaping.displayed(nil, ghostRemaining: "tomorrow"))
    }
}
