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
