import HunchCore
import Testing
@testable import HunchPrompt

/// Line-anchored screen window (crunch job 26, off by default).
@Suite struct ScreenLineWindowTests {
    let counter = WordCounter()
    // Six lines of two words each (12 words).
    let screen = "a1 a2\nb1 b2\nc1 c2\nd1 d2\ne1 e2\nf1 f2"

    @Test func wholeTextWhenItFits() {
        let r = Budget.tailLines(screen, maxTokens: 12, anchor: nil, counter: counter)
        #expect(r.text == screen)
        #expect(r.firstLine == "a1 a2")
    }

    @Test func cutsAtALineWithHeadroom() {
        // 7 words allowed; 90 % headroom = 6 words: the last three whole lines, not a mid-line cut.
        let r = Budget.tailLines(screen, maxTokens: 7, anchor: nil, counter: counter)
        #expect(r.text == "d1 d2\ne1 e2\nf1 f2")
        #expect(r.firstLine == "d1 d2")
        #expect(Budget.tail(screen, maxTokens: 7, counter: counter).hasPrefix("c2"))
    }

    @Test func keepsTheAnchorWhileItFits() {
        // A new line at the end: the block from the old start (c) still fits 10 words, so it stays at c.
        let grown = screen + "\ng1 g2"
        let r = Budget.tailLines(grown, maxTokens: 10, anchor: "c1 c2", counter: counter)
        #expect(r.text == "c1 c2\nd1 d2\ne1 e2\nf1 f2\ng1 g2")
        #expect(r.firstLine == "c1 c2")
    }

    @Test func movesOnWhenTheAnchorNoLongerFits() {
        let grown = screen + "\ng1 g2\nh1 h2"
        // From c: 12 words > 9. Cut with headroom (8 words): from e.
        let r = Budget.tailLines(grown, maxTokens: 9, anchor: "c1 c2", counter: counter)
        #expect(r.firstLine == "e1 e2")
        // The anchor scrolled off: same headroom cut.
        let gone = Budget.tailLines("x1 x2\n" + "d1 d2\ne1 e2\nf1 f2\ng1 g2\nh1 h2", maxTokens: 9,
                                    anchor: "a1 a2", counter: counter)
        #expect(gone.firstLine == "e1 e2")
    }

    @Test func fallsBackToAWordCutForOneHugeLine() {
        let r = Budget.tailLines("one two three four five six", maxTokens: 3, anchor: nil, counter: counter)
        #expect(r.text == "four five six")
        #expect(r.firstLine == nil)
    }

    @Test func framersUseTheWindowOnlyWhenAsked() {
        var input = PromptInput(before: "Sounds good", surface: .chat)
        input.screenContext = screen
        input.screenTokenLimit = 7
        let framer = ChatPrefillFramer()
        let off = framer.frame(input, profile: gemmaInstruct, budget: 4000, counter: counter)
        input.screenLineWindow = true
        input.screenStartHint = "c1 c2"
        let on = framer.frame(input, profile: gemmaInstruct, budget: 4000, counter: counter)
        let text = { (f: FramedPrompt) in f.segments.map(\.text).joined() }
        #expect(text(off).contains("c2\nd1 d2"))
        #expect(!text(off).contains("c1 c2"))
        // From c is 8 words > 7: the anchor doesn't fit, so the headroom cut starts at d.
        #expect(text(on).contains("d1 d2\ne1 e2\nf1 f2"))
        #expect(!text(on).contains("c2"))
    }

    // MARK: Speaker runs (crunch job 27)

    @Test func cutInsideARunCarriesItsLabel() {
        let chat = "Them: a1 a2\nb1 b2\nMe: c1 c2\nThem: d1 d2\ne1 e2\nf1 f2"
        // 90 % of 7 = 6 words: from "e1 e2", inside Them's run.
        let r = Budget.tailLines(chat, maxTokens: 7, anchor: nil, speakerRuns: true, counter: counter)
        #expect(r.text == "Them: e1 e2\nf1 f2")
        #expect(r.firstLine == "e1 e2")
        // The anchor keeps matching the line as it is in the screen text.
        let grown = chat + "\ng1 g2"
        let again = Budget.tailLines(grown, maxTokens: 9, anchor: "e1 e2", speakerRuns: true, counter: counter)
        #expect(again.text == "Them: e1 e2\nf1 f2\ng1 g2")
        // Off: no label added.
        #expect(Budget.tailLines(chat, maxTokens: 7, anchor: nil, speakerRuns: false, counter: counter).text
                == "e1 e2\nf1 f2")
    }

    @Test func noLabelOutsideALabeledChat() {
        let doc = "Note: a1 a2\nb1 b2\nc1 c2\nd1 d2"
        #expect(Budget.tailLines(doc, maxTokens: 5, anchor: nil, speakerRuns: true, counter: counter).text
                == "c1 c2\nd1 d2")
    }
}
