import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import HunchScreen

private func system(_ size: CGFloat) -> CTFont { CTFontCreateUIFontForLanguage(.system, size, nil)! }

/// A fake dark message box (the new Discord's) at 2 px per point: each line drawn by the host at
/// `hostSize` from `start` (pixels), baselines `lineHeight` pixels apart ending at `lastBaseline`;
/// optionally the host's caret bar after the last line and the box's icons far right.
private struct FakeBox {
    var lines: [String]
    var hostSize: CGFloat = 15.3
    var start: Double = 40
    var width = 1700
    var height = 120
    var lastBaseline = 92.0
    var lineHeight = 44.0
    var caretBar = false
    var icons = true
    var extra: [(text: String, start: Double, baseline: Double)] = []
    /// A busy picture right of the field (the desktop beside the host's window).
    var wallpaper = false

    var font: CTFont { system(hostSize) }

    func lineEnd(_ i: Int) -> Double { start + TemplateMatch.lineWidth(lines[i], font: font) * 2 }

    var gray: [UInt8] {
        var coverage = [Float](repeating: 0, count: width * height)
        func draw(_ text: String, start: Double, baseline: Double) {
            let advance = TemplateMatch.lineWidth(text, font: font) * 2
            let c = TemplateMatch.render(text, font: font, width: width, height: height, scale: 2,
                                         rightEdge: start + advance, baselineRow: baseline)!
            for i in c.indices { coverage[i] = max(coverage[i], c[i]) }
        }
        for (i, line) in lines.enumerated() {
            draw(line, start: start, baseline: lastBaseline - Double(lines.count - 1 - i) * lineHeight)
        }
        for e in extra { draw(e.text, start: e.start, baseline: e.baseline) }
        if caretBar {
            let x = Int((lineEnd(lines.count - 1) + 2).rounded())
            for y in Int(lastBaseline - 27)...Int(lastBaseline + 8) { for dx in 0..<3 { coverage[y * width + x + dx] = 255 } }
        }
        if icons {
            for x0 in stride(from: width - 140, to: width - 10, by: 46) {
                for y in Int(lastBaseline - 22)..<Int(lastBaseline + 2) { for x in x0..<(x0 + 30) { coverage[y * width + x] = 255 } }
            }
        }
        return coverage.map { UInt8((38 + (235 - 38) * Double($0) / 255).rounded()) }
    }

    /// Sizes around the host's, as after a first look (`TypedTextLocator` narrows them to the size
    /// known for the app); `oneLineCaretAtTheRealEnd` tries every size.
    func find(_ before: String, sizes: [CGFloat] = stride(from: 14.75, through: 15.75, by: 0.25).map { $0 },
              preferRows: ClosedRange<Double>? = nil) -> InkCaretFind? {
        InkCaret.find(gray: gray, width: width, height: height, scale: 2, before: before, sizes: sizes,
                      font: system, preferRows: preferRows ?? 0...Double(height), fieldColumns: 0...1250)
    }
}

private let firstLine = "checking where the caret sits in this box with a long draft that should wrap onto a"
private let secondLine = "second line once it gets past the icons on the right side ok"

@Suite struct InkCaretTests {
    @Test func tailsTakeTheLastWordsAtAWordStart() {
        let t = InkCaret.tails(before: "trying to see if the thing is working right now.")
        #expect(t.map(\.text) == ["working right now.", "now.", ] || t.map(\.text) == ["the thing is working right now.", "now."]
                || t.first?.text.hasSuffix("right now.") == true)
        #expect(t.allSatisfy { !$0.isWholeText })
        let short = InkCaret.tails(before: "hey there ")
        #expect(short.first == .init(text: "hey there ", isWholeText: true))
        #expect(short.contains { $0.text == "there " })
        // A tiny last word goes with the one before it, and alone after that.
        let ok = InkCaret.tails(before: firstLine + " " + secondLine)
        #expect(ok.contains { $0.text == "side ok" })
        #expect(!ok.contains { $0.text == "ok" }, "two letters are too few to match")
        #expect(InkCaret.tails(before: "line one\n").isEmpty)
        #expect(InkCaret.tails(before: "line one\nnext").map(\.text) == ["next"])
        #expect(InkCaret.tails(before: "line one\nnext").first?.isWholeText == false)
    }

    /// The host's face runs 1.5% wider than ours: the caret still lands at the line's real end,
    /// and the whole text's start is reported.
    @Test func oneLineCaretAtTheRealEnd() throws {
        let text = "trying to see if the thing is working right now."
        let box = FakeBox(lines: [text])
        let found = try #require(box.find(text, sizes: TemplateMatch.locateSizes(fieldHeight: 28)))
        #expect(abs(found.caretColumn - box.lineEnd(0)) <= 2, "caret \(found.caretColumn) want \(box.lineEnd(0))")
        #expect(abs(found.baselineRow - 92) <= 1.5, "baseline \(found.baselineRow)")
        #expect(!found.hostCaret)
        #expect(found.lineStartColumn == nil, "the tail isn't the whole text")
        let short = FakeBox(lines: ["see you soon"])
        let s = try #require(short.find("see you soon"))
        #expect(abs((s.lineStartColumn ?? -99) - 40) <= 2, "start \(String(describing: s.lineStartColumn))")
        #expect(abs(s.caretColumn - short.lineEnd(0)) <= 2)
    }

    @Test func trailingSpaceMovesTheCaretOn() throws {
        let box = FakeBox(lines: ["see you soon "])
        let found = try #require(box.find("see you soon "))
        #expect(abs(found.caretColumn - box.lineEnd(0)) <= 2, "caret \(found.caretColumn) want \(box.lineEnd(0))")
    }

    @Test func hostCaretBarGivesTheCaret() throws {
        let text = "trying to see if the thing is working right now."
        var box = FakeBox(lines: [text])
        box.caretBar = true
        let found = try #require(box.find(text))
        #expect(found.hostCaret)
        #expect(abs(found.caretColumn - (box.lineEnd(0) + 3)) <= 1, "caret \(found.caretColumn) want \(box.lineEnd(0) + 3)")
    }

    /// The point of the method: a wrapped message's caret is on its bottom line, found the same
    /// way as on the first, with no guessing which words wrapped.
    @Test func wrappedCaretOnTheBottomLine() throws {
        let box = FakeBox(lines: [firstLine, secondLine])
        let found = try #require(box.find(firstLine + " " + secondLine))
        #expect(abs(found.caretColumn - box.lineEnd(1)) <= 2, "caret \(found.caretColumn) want \(box.lineEnd(1))")
        #expect(abs(found.baselineRow - 92) <= 1.5, "baseline \(found.baselineRow)")
    }

    /// Live in Discord, 2026-12-13: the desktop picture beside the window outweighed the field's own
    /// lines in a whole-capture row search, and a third line (after Shift+Return) was never found.
    @Test func thirdLineBesideABusyPicture() throws {
        var box = FakeBox(lines: ["stressful for everyone", "also can you check "], icons: false)
        box.wallpaper = true
        let found = try #require(box.find("so about the trip next weekend, stressful for everyone\nalso can you check "))
        #expect(abs(found.baselineRow - 92) <= 1.5, "baseline \(found.baselineRow)")
        #expect(abs(found.caretColumn - box.lineEnd(1)) <= 2, "caret \(found.caretColumn) want \(box.lineEnd(1))")
    }

    /// Right after the text wraps the bottom line holds a single word: the longer tails straddle the
    /// wrap, the last word alone is found.
    @Test func justWrappedLineHoldsOneWord() throws {
        let box = FakeBox(lines: [firstLine + " second line once it gets past the icons on the right", "sidewalk"])
        let found = try #require(box.find(box.lines.joined(separator: " ")))
        #expect(abs(found.caretColumn - box.lineEnd(1)) <= 2, "caret \(found.caretColumn) want \(box.lineEnd(1))")
        #expect(abs(found.baselineRow - 92) <= 1.5, "baseline \(found.baselineRow)")
    }

    /// The same last words on an earlier line: the lowest line inside the field wins.
    @Test func lowestLineWins() throws {
        let box = FakeBox(lines: ["we can meet at the usual place", "or not, we can meet at the usual place"])
        let found = try #require(box.find(box.lines.joined(separator: "\n")))
        #expect(abs(found.baselineRow - 92) <= 1.5, "baseline \(found.baselineRow)")
        #expect(abs(found.caretColumn - box.lineEnd(1)) <= 2)
    }

    /// Chrome's dropdown repeats the typed text under the address bar: a match outside the field's
    /// rows loses to the one inside.
    @Test func matchInsideTheFieldRowsWins() throws {
        var box = FakeBox(lines: ["weather in lisbon"], height: 160, lastBaseline: 50)
        box.icons = false
        box.extra = [("weather in lisbon", 80, 130)]
        let found = try #require(box.find("weather in lisbon", preferRows: 0...70))
        #expect(abs(found.baselineRow - 50) <= 1.5, "baseline \(found.baselineRow)")
    }

    /// A capture taken before the host painted the newest letter isn't the typed text's end.
    @Test func staleCaptureFindsNothing() throws {
        let typed = "trying to see if the thing is working right now"
        let box = FakeBox(lines: ["trying to see if the thing is working right no"])
        let found = box.find(typed)
        if let found {
            // If anything is found, it must not be a caret short of the real end.
            Issue.record("stale capture placed a caret at \(found.caretColumn) score \(found.score)")
        }
    }

    /// Other text drawn right after the typed words (a host's inline completion) isn't a caret.
    @Test func textRightAfterFindsNothing() {
        let box = FakeBox(lines: ["how to make sourdough bread recipe and more"], icons: false)
        #expect(box.find("how to make sour") == nil)
    }

    /// The placeholder (or any other text) where nothing typed shows.
    @Test func otherTextFindsNothing() {
        let box = FakeBox(lines: ["Message #claude"])
        #expect(box.find("see you there") == nil)
    }

    /// Kept from the width-scale tests: the fine pass finds a size between quarter points.
    @Test func finePassFitsBetweenQuarterPoints() throws {
        let line = "yeah that works for me. but also i\u{2019}m thinking if i could make the 6pm the day before without it"
        let box = FakeBox(lines: [line], hostSize: 15.2, height: 56, lastBaseline: 36)
        let found = try #require(TemplateMatch.locate(gray: box.gray, width: 1700, height: 56, scale: 2, text: line,
                                                      sizes: TemplateMatch.locateSizes(fieldHeight: 28), font: system,
                                                      finePass: true))
        #expect(abs(found.pointSize - 15.2) <= 0.06, "size \(found.pointSize)")
        #expect(found.isConfident, "score \(found.score) trailing \(found.trailingInk)")
    }
}
