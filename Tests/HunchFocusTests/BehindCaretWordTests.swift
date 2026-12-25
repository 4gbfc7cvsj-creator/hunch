import CoreGraphics
import Testing
@testable import HunchFocus

// The faint line under a fixed word: a host answering a word's range with the whole line or field
// box (Chromium, Electron) must not get a line under that box.

@Test func wordSizedBoxFits() {
    #expect(BehindCaret.fitsWord(CGRect(x: 100, y: 200, width: 24, height: 17), characters: 3))
    #expect(BehindCaret.fitsWord(CGRect(x: 100, y: 200, width: 80, height: 17), characters: 10))
}

@Test func lineOrFieldBoxDoesNotFit() {
    #expect(!BehindCaret.fitsWord(CGRect(x: 100, y: 200, width: 640, height: 17), characters: 3))
    #expect(!BehindCaret.fitsWord(CGRect(x: 100, y: 200, width: 600, height: 120), characters: 5))
}

// The line under a fixed word is placed from a read a little older than the lookup: keys typed
// since then must not move it.

@Test func nothingTypedSinceTheRead() {
    #expect(BehindCaret.typedSince(window: "I went tomorrow ", textToCaret: "tomorrow ") == 0)
}

@Test func keysTypedSinceTheReadAreCounted() {
    #expect(BehindCaret.typedSince(window: "I went tomorrow an", textToCaret: "tomorrow ") == 2)
    // UTF-16 units: an emoji typed since counts two.
    #expect(BehindCaret.typedSince(window: "x tomorrow 😀", textToCaret: "tomorrow ") == 2)
}

@Test func textNoLongerThereIsNil() {
    // Backspaced into it.
    #expect(BehindCaret.typedSince(window: "I went tomorro", textToCaret: "tomorrow ") == nil)
    // More typed than the slack.
    let long = String(repeating: "a", count: BehindCaret.typedSlack + 1)
    #expect(BehindCaret.typedSince(window: "tomorrow " + long, textToCaret: "tomorrow ") == nil)
}

@Test func nearestOccurrenceWins() {
    #expect(BehindCaret.typedSince(window: "the cat the ", textToCaret: "the ") == 0)
    #expect(BehindCaret.typedSince(window: "the cat the c", textToCaret: "the ") == 1)
}

@Test func longTextChecksOnlyItsEnd() {
    let text = String(repeating: "word ", count: 40)
    #expect(BehindCaret.windowLength(textToCaret: text) == BehindCaret.checkedTail + BehindCaret.typedSlack)
    let window = String(text.suffix(BehindCaret.checkedTail)) + "ok"
    #expect(BehindCaret.typedSince(window: window, textToCaret: text) == 2)
}

// Chromium: the field gives no bounds by index, the static text pieces inside it do.

@Test func aWordIsFoundInItsPiece() throws {
    let text = "We beleive it.\n\nThe second\u{A0}part teh end"
    let leaves = ["We ", "beleive", " it.", "The second part ", "teh end"]
    let first = try #require(BehindCaret.leaf(leaves, in: text, holding: 3..<10))
    #expect(first.index == 1 && first.location == 0)
    let start = text.utf16.count - 7
    let last = try #require(BehindCaret.leaf(leaves, in: text, holding: start..<(start + 3)))
    #expect(last.index == 4 && last.location == 0)
}

@Test func noPieceWhenTheWordSpansTwoOrTheTextDiffers() {
    #expect(BehindCaret.leaf(["We be", "leive"], in: "We beleive", holding: 3..<10) == nil)
    #expect(BehindCaret.leaf(["Placeholder", "We beleive"], in: "We beleive", holding: 3..<10) == nil)
    #expect(BehindCaret.leaf([], in: "We beleive", holding: 3..<10) == nil)
}
