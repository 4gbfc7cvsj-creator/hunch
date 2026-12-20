import AppKit
import XCTest
@testable import HunchOverlay

final class LiveWordsBubblePlacementTests: XCTestCase {
    let visible = CGRect(x: 0, y: 0, width: 1000, height: 800)
    let size = CGSize(width: 300, height: 60)

    func testCoversTheBoxGrowingUpFromItsBottom() {
        let box = CGRect(x: 100, y: 40, width: 500, height: 30)
        let size = LiveWordsBubble.size(width: 500, textHeight: 80, box: box, visible: visible)
        let frame = LiveWordsBubble.placement(size: size, box: box, caret: CGRect(x: 120, y: 45, width: 1, height: 16),
                                              visible: visible)
        XCTAssertEqual(frame, CGRect(x: 100, y: 40, width: 500, height: 98))
    }

    func testAtLeastAsTallAsTheBox() {
        let box = CGRect(x: 100, y: 40, width: 500, height: 120)
        XCTAssertEqual(LiveWordsBubble.size(width: 500, textHeight: 16, box: box, visible: visible).height, 120)
    }

    func testClampsAtTheTopKeepingTheBottom() {
        let box = CGRect(x: 100, y: 600, width: 500, height: 30)
        let size = LiveWordsBubble.size(width: 500, textHeight: 1000, box: box, visible: visible)
        let frame = LiveWordsBubble.placement(size: size, box: box, caret: box, visible: visible)
        XCTAssertEqual(frame.minY, 600)
        XCTAssertEqual(frame.maxY, 796)
    }

    func testCaretPlacementBelowWhenNoRoomAbove() {
        let caret = CGRect(x: 120, y: 745, width: 1, height: 16)
        let frame = LiveWordsBubble.placement(size: size, box: nil, caret: caret, visible: visible)
        XCTAssertEqual(frame.maxY, 739)
    }

    func testNextToTheCaretWithoutABox() {
        let caret = CGRect(x: 200, y: 300, width: 1, height: 16)
        let frame = LiveWordsBubble.placement(size: size, box: nil, caret: caret, visible: visible)
        XCTAssertEqual(frame.origin, CGPoint(x: 190, y: 322))
    }

    @MainActor func testHostTextColorGetsLighterForTheDictation() {
        let colors = LiveWordsBubble.colors(typed: NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        XCTAssertEqual(colors.map(\.alphaComponent), [1, 0.6, 0.4])
    }

    func testStaysOnScreen() {
        let box = CGRect(x: 900, y: 40, width: 200, height: 30)
        let frame = LiveWordsBubble.placement(size: size, box: box, caret: box, visible: visible)
        XCTAssertEqual(frame.maxX, 996)
    }

    @MainActor func testLongTextKeepsItsEnd() {
        let heard = Array(repeating: "words heard earlier", count: 40).joined(separator: " ")
        let text = LiveWordsBubble.lastLines(typed: "", heard: heard, rough: "said just now", width: 300, maxHeight: 64).string
        XCTAssertTrue(text.hasPrefix("\u{2026}"))
        XCTAssertTrue(text.hasSuffix("said just now"))
        XCTAssertLessThan(text.count, heard.count)
    }

    func testAsWideAsTheTextBox() {
        XCTAssertEqual(LiveWordsBubble.width(box: CGRect(x: 0, y: 0, width: 900, height: 30), visible: visible), 900)
        XCTAssertEqual(LiveWordsBubble.width(box: CGRect(x: 0, y: 0, width: 100, height: 30), visible: visible), 220)
        XCTAssertEqual(LiveWordsBubble.width(box: nil, visible: visible), 520)
        XCTAssertEqual(LiveWordsBubble.width(box: CGRect(x: 0, y: 0, width: 2000, height: 30), visible: visible), 992)
    }

    func testRoomFromTheBoxBottomToTheTop() {
        // 800 high screen: everything above the box's bottom edge, less the margin and insets.
        let box = CGRect(x: 0, y: 40, width: 500, height: 30)
        XCTAssertEqual(LiveWordsBubble.textRoom(box: box, caret: box, visible: visible), 800 - 4 - 40 - 18)
    }

    func testRoomWithoutABoxIntoTheLargerSide() {
        let caret = CGRect(x: 0, y: 40, width: 1, height: 16)
        XCTAssertEqual(LiveWordsBubble.textRoom(box: nil, caret: caret, visible: visible), 800 - 4 - 62 - 18)
    }

    @MainActor func testGrowsWithTheDictation() {
        let heard = Array(repeating: "words heard earlier", count: 40).joined(separator: " ")
        let text = LiveWordsBubble.lastLines(typed: "", heard: heard, rough: "", width: 300, maxHeight: 2000).string
        XCTAssertEqual(text, heard)
    }

    @MainActor func testShortTextWhole() {
        XCTAssertEqual(LiveWordsBubble.lastLines(typed: "", heard: "Hello there.", rough: "how are", width: 300, maxHeight: 64).string,
                       "Hello there. how are")
        XCTAssertEqual(LiveWordsBubble.lastLines(typed: "", heard: "", rough: "how are", width: 300, maxHeight: 64).string, "how are")
    }

    @MainActor func testTypedTextFirstThenTheDictation() {
        XCTAssertEqual(LiveWordsBubble.lastLines(typed: "I typed this by hand", heard: "and now", rough: "dictating",
                                                 width: 300).string,
                       "I typed this by hand and now dictating")
    }

    @MainActor func testTypedTextTrimmedBeforeTheDictation() {
        let typed = Array(repeating: "typed by hand earlier", count: 40).joined(separator: " ")
        let text = LiveWordsBubble.lastLines(typed: typed, heard: "and now I'm dictating", rough: "this", width: 300, maxHeight: 64)
        XCTAssertTrue(text.string.hasPrefix("\u{2026}"))
        XCTAssertTrue(text.string.hasSuffix("and now I'm dictating this"))
        XCTAssertLessThan(text.string.count, typed.count)
        // The cut came out of the typed text: it still leads, in the text color.
        let lead = text.attribute(.foregroundColor, at: 1, effectiveRange: nil) as? NSColor
        XCTAssertEqual(lead, NSColor.labelColor)
    }
}

@MainActor
final class LiveWordsBubbleSweepLinesTests: XCTestCase {
    func testLineRectsFollowTheDrawnLinesInReadingOrder() {
        let words = Array(repeating: "dictation", count: 40).joined(separator: " ")
        let text = LiveWordsBubble.lastLines(typed: "", heard: words, rough: "", width: 300)
        let rects = LiveWordsBubble.lineRects(text, width: 300)
        let drawn = text.boundingRect(with: CGSize(width: 300, height: CGFloat.greatestFiniteMagnitude),
                                      options: [.usesLineFragmentOrigin, .usesFontLeading]).height
        XCTAssertGreaterThan(rects.count, 2)
        // Top-down, stacked, and together as tall as the text draws.
        XCTAssertEqual(rects.first?.minY, 0)
        for (a, b) in zip(rects, rects.dropFirst()) { XCTAssertEqual(a.maxY, b.minY, accuracy: 0.5) }
        XCTAssertEqual(rects.last?.maxY ?? 0, drawn, accuracy: 1)
        XCTAssertTrue(rects.allSatisfy { $0.width > 0 && $0.maxX <= 300.5 })
    }

    func testNoTextNoLines() {
        XCTAssertTrue(LiveWordsBubble.lineRects(NSAttributedString(), width: 300).isEmpty)
    }
}
