import Testing
@testable import HunchPrompt

@Suite struct ScreenStickyLinesTests {
    let previous = ["to teach you this lesson old man", "Ran 3 commands, finished a background command",
                    "short one", "see you at 5", "newest message here"]

    @Test func ocrReReadKeepsThePreviousText() {
        let new = ["to teach you this lesson oid man", "Ran 3 commands, finished a backaround command",
                   "short one", "see you at 5", "newest message here"]
        #expect(ScreenStickyLines.apply(previous: previous, new: new) == previous)
    }

    @Test func realChangesStay() {
        // A line that grew (text streaming in), a short line with a real edit, and the last two lines.
        let new = ["to teach you this lesson old man, ok", "Ran 3 commands, finished a background command",
                   "short two", "see you at 6", "newest message hera"]
        let out = ScreenStickyLines.apply(previous: previous, new: new)
        #expect(out[0] == new[0])
        #expect(out[2] == "short two")
        #expect(out[3] == "see you at 6")
        #expect(out[4] == "newest message hera")
    }

    @Test func followsAScroll() {
        // Two lines scrolled off the top, one new line at the bottom: matches are found by position.
        let new = ["short one", "see you at 5", "newest message here", "a brand new line"]
        let jitter = ["to teach you this lesson old man", "Ran 3 commands, finished a background commnnd",
                      "x", "y", "z", "w"]
        #expect(ScreenStickyLines.apply(previous: previous, new: new) == new)
        #expect(ScreenStickyLines.apply(previous: previous, new: jitter)[1] == previous[1])
    }

    @Test func similarity() {
        #expect(ScreenStickyLines.similarity("old man", "oid man") > 0.85)
        #expect(ScreenStickyLines.similarity("", "") == 1)
        #expect(ScreenStickyLines.similarity("abc", "") == 0)
    }
}
