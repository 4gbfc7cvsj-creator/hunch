import AppKit
import CoreGraphics
import CoreText
import Testing
import HunchCore
@testable import HunchScreen

/// A made-up Docs window, drawn the way Chrome shows a page at 100 %: a pale gray canvas, a white
/// page whose text column starts one inch in, Arial at 11 pt (14.67 screen points), 1.15 spacing.
struct DocsPage {
    var paragraphs: [String]
    var pointSize: CGFloat = 14.67
    var scale: CGFloat = 2
    var windowSize = CGSize(width: 1376, height: 900)
    /// Window origin, global top-left points.
    var origin = CGPoint(x: 0, y: 40)
    var pageLeft: CGFloat = 280
    var pageWidth: CGFloat = 816
    var pageTop: CGFloat = 170
    var margin: CGFloat = 96
    /// Draw Docs' caret after the last paragraph's text.
    var caret = true
    var dark = false
    var family = "Arial"

    var columnLeft: CGFloat { pageLeft + margin }
    var columnWidth: CGFloat { pageWidth - margin * 2 }

    var font: CTFont {
        CTFontCreateWithName((family == "Arial" ? "ArialMT" : family) as CFString, pointSize, nil)
    }

    /// Lines as Docs wraps them: greedy at word boundaries within the text column.
    func lines() -> [(text: String, paragraph: Int)] {
        var out: [(String, Int)] = []
        for (index, paragraph) in paragraphs.enumerated() {
            var current = ""
            for word in paragraph.split(separator: " ", omittingEmptySubsequences: false) {
                let attempt = current.isEmpty ? String(word) : current + " " + word
                if TemplateMatch.lineWidth(attempt, font: font) > Double(columnWidth), !current.isEmpty {
                    out.append((current + " ", index))
                    current = String(word)
                } else {
                    current = attempt
                }
            }
            out.append((current, index))
        }
        return out
    }

    var lineHeight: CGFloat {
        let f = font
        return (CTFontGetAscent(f) + CTFontGetDescent(f) + CTFontGetLeading(f)) * 1.15
    }

    /// Baseline of line `i`, window points from the top.
    func baseline(_ i: Int) -> CGFloat { pageTop + margin + CTFontGetAscent(font) + CGFloat(i) * lineHeight }

    func render() -> TextCalibrationProbe.CapturedStrip {
        let w = Int(windowSize.width * scale), h = Int(windowSize.height * scale)
        let space = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let canvas = dark ? CGColor(gray: 0.12, alpha: 1) : CGColor(red: 0.976, green: 0.984, blue: 0.992, alpha: 1)
        let paper = dark ? CGColor(gray: 0.18, alpha: 1) : CGColor(gray: 1, alpha: 1)
        let ink = dark ? CGColor(gray: 0.9, alpha: 1) : CGColor(gray: 0.13, alpha: 1)
        ctx.setFillColor(canvas)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: scale, y: scale)
        // Flip to top-left points.
        ctx.translateBy(x: 0, y: windowSize.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.setFillColor(paper)
        ctx.fill(CGRect(x: pageLeft, y: pageTop, width: pageWidth, height: windowSize.height))
        // Menu row, so the page isn't the only text.
        draw("File  Edit  View  Insert  Format  Tools  Extensions  Help", at: CGPoint(x: 70, y: 60),
             font: CTFontCreateWithName("ArialMT" as CFString, 14, nil), color: ink, in: ctx)
        let all = lines()
        for (i, line) in all.enumerated() {
            draw(line.text, at: CGPoint(x: columnLeft, y: baseline(i)), font: font, color: ink, in: ctx)
        }
        if caret, let last = all.last {
            let x = columnLeft + CGFloat(TemplateMatch.lineWidth(last.text, font: font))
            let b = baseline(all.count - 1)
            ctx.setFillColor(ink)
            ctx.fill(CGRect(x: x + 0.5, y: b - CTFontGetAscent(font), width: 1, height: CTFontGetAscent(font) + CTFontGetDescent(font)))
        }
        let image = ctx.makeImage()!
        return TextCalibrationProbe.CapturedStrip(image: image, gray: TextCalibrationProbe.grayscale(image)!,
                                                  inside: CGRect(origin: origin, size: windowSize),
                                                  pixelsPerPoint: scale, primaryHeight: 1000)
    }

    private func draw(_ text: String, at p: CGPoint, font: CTFont, color: CGColor, in ctx: CGContext) {
        let attr = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color])
        let line = CTLineCreateWithAttributedString(attr)
        ctx.saveGState()
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.textPosition = p
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}

/// Where the anchor should put the line start (AppKit x) and baseline (AppKit y).
private func expected(_ page: DocsPage, line i: Int) -> (x: CGFloat, baseline: CGFloat) {
    (page.origin.x + page.columnLeft, 1000 - (page.origin.y + page.baseline(i)))
}

@Suite(.serialized) struct DocsPageLocateTests {
    static let first = "Typing here to get samples of suggestions that might look wrong"
    static let second = "And if i keep typing and reach a second line, by the end of the first o"

    @Test func firstParagraphLineIsFound() async {
        let page = DocsPage(paragraphs: [Self.first])
        let result = await DocsCaretLocator.anchor(in: page.render(), paragraph: Self.first, font: nil)
        let want = expected(page, line: 0)
        #expect(result.anchor != nil, "\(result.note)")
        #expect(abs((result.anchor?.startX ?? 0) - want.x) < 1.5, "\(result.note)")
        #expect(abs((result.anchor?.baseline ?? 0) - want.baseline) < 1.5, "\(result.note)")
    }

    /// The 2026-12-01 report: the caret in a second paragraph was never found.
    @Test func secondParagraphLineIsFound() async {
        let page = DocsPage(paragraphs: [Self.first, Self.second])
        let result = await DocsCaretLocator.anchor(in: page.render(), paragraph: Self.second, font: nil)
        let want = expected(page, line: page.lines().count - 1)
        #expect(result.anchor != nil, "\(result.note)")
        #expect(abs((result.anchor?.startX ?? 0) - want.x) < 1.5, "\(result.note)")
        #expect(abs((result.anchor?.baseline ?? 0) - want.baseline) < 1.5, "\(result.note)")
    }

    /// Docs capitalizes a lone "i" on screen; the box may still hold what was typed.
    @Test func secondParagraphWithDocsCapitalI() async {
        let page = DocsPage(paragraphs: [Self.first, Self.second.replacingOccurrences(of: " i ", with: " I ")])
        let result = await DocsCaretLocator.anchor(in: page.render(), paragraph: Self.second, font: nil)
        #expect(result.anchor != nil, "\(result.note)")
    }

    /// The 2026-12-02 report: a shorter paragraph above doesn't cut the next line short.
    @Test func shorterParagraphAboveIsNotTheEdge() async {
        let typing = "And here is the second"
        let page = DocsPage(paragraphs: [Self.first, typing])
        let result = await DocsCaretLocator.anchor(in: page.render(), paragraph: typing,
                                                   document: Self.first + "\n" + typing, font: nil)
        let edge = page.origin.x + page.columnLeft + page.columnWidth
        #expect(result.anchor != nil, "\(result.note)")
        #expect((result.anchor?.rightLimit ?? 0) >= edge - 1, "limit \(result.anchor?.rightLimit ?? 0) edge \(edge)")
    }

    @Test func wrappedParagraphFindsItsLastLine() async {
        let long = Self.second + "ne, the suggestion should still show up right where the caret is now"
        let page = DocsPage(paragraphs: [Self.first, long])
        #expect(page.lines().count == 3)
        let result = await DocsCaretLocator.anchor(in: page.render(), paragraph: long, font: nil)
        let want = expected(page, line: 2)
        #expect(result.anchor != nil, "\(result.note)")
        #expect(abs((result.anchor?.startX ?? 0) - want.x) < 1.5, "\(result.note)")
        // The right limit is the text column's edge (within a word past it), not the window's.
        let edge = page.origin.x + page.columnLeft + page.columnWidth
        let limit = result.anchor?.rightLimit ?? 0
        #expect(limit >= edge - 1 && limit <= edge + 60, "limit \(limit) edge \(edge) \(result.note)")
    }
}

@Suite struct DocsColumnTests {
    private let measure: (String) -> CGFloat = { CGFloat($0.count) * 7 }
    private let wrappedText = "Typing here to get samples of suggestions that"
    private var document: String { wrappedText + " might look wrong\nTyping here" }

    @Test func wrappedLineBoundsTheColumnByTheLineAbove() {
        let above = CGRect(x: 300, y: 400, width: 600, height: 17)
        let line = CGRect(x: 300, y: 420, width: 200, height: 17)
        let right = DocsCanvas.columnRight(line: line, lineText: "should still show", wrapped: true, startX: 300,
                                           em: 14.67, lines: [("x", above), ("should still show", line)],
                                           document: "", measure: measure)
        #expect(right == CGFloat(949))   // 900 + " should"
    }

    @Test func firstLineUsesAWiderWrappedLineInTheSameColumn() {
        let other = CGRect(x: 301, y: 300, width: 600, height: 17)
        let menu = CGRect(x: 60, y: 60, width: 1200, height: 17)
        let line = CGRect(x: 300, y: 420, width: 200, height: 17)
        let right = DocsCanvas.columnRight(line: line, lineText: "Typing here", wrapped: false, startX: 300,
                                           em: 14.67, lines: [("File Edit View Insert Format", menu),
                                                              (wrappedText, other), ("Typing here", line)],
                                           document: document, measure: measure)
        #expect(abs((right ?? 0) - (901 + 14.67 * 2.5)) < 0.01)
    }

    /// The 2026-12-02 report: a shorter paragraph above ("…shared doc.") was taken for the column's
    /// edge, so the next line's suggestion showed as a chip well inside the page.
    @Test func paragraphEndAboveIsNotTheEdge() {
        let other = CGRect(x: 301, y: 300, width: 600, height: 17)
        let line = CGRect(x: 300, y: 420, width: 200, height: 17)
        let first = "Typing here to so how suggestions show up in the shared doc."
        #expect(DocsCanvas.columnRight(line: line, lineText: "And here is", wrapped: false, startX: 300, em: 14.67,
                                       lines: [(first, other), ("And here is", line)],
                                       document: first + "\nAnd here is", measure: measure) == nil)
        // OCR's slips don't change that.
        #expect(DocsCanvas.columnRight(line: line, lineText: "And here is", wrapped: false, startX: 300, em: 14.67,
                                       lines: [("Typing here to so how suggestions show up in the shared doc", other),
                                               ("And here is", line)],
                                       document: first + "\nAnd here is", measure: measure) == nil)
    }

    @Test func lineNotInTheDocumentSaysNothing() {
        let other = CGRect(x: 301, y: 300, width: 600, height: 17)
        let line = CGRect(x: 300, y: 420, width: 200, height: 17)
        #expect(DocsCanvas.columnRight(line: line, lineText: "Typing here", wrapped: false, startX: 300, em: 14.67,
                                       lines: [("Something else entirely on the page", other), ("Typing here", line)],
                                       document: document, measure: measure) == nil)
    }

    @Test func nothingWiderMeansUnknown() {
        let line = CGRect(x: 300, y: 420, width: 400, height: 17)
        let short = CGRect(x: 300, y: 300, width: 200, height: 17)
        #expect(DocsCanvas.columnRight(line: line, lineText: "Typing here", wrapped: false, startX: 300, em: 14.67,
                                       lines: [(wrappedText, short), ("Typing here", line)],
                                       document: document, measure: measure) == nil)
    }
}

@Suite(.serialized) struct DocsPageFacesTests {
    /// Chrome reports only the size (14.66667) whatever the document's font: a Times page fits
    /// with the fallback faces, and the anchor says which face to measure with.
    @Test func timesPageFitsWithAFallbackFace() async {
        var page = DocsPage(paragraphs: [DocsPageLocateTests.first, DocsPageLocateTests.second])
        page.family = "TimesNewRomanPSMT"
        let result = await DocsCaretLocator.anchor(in: page.render(), paragraph: DocsPageLocateTests.second,
                                                   font: FontHint(pointSize: 14.66667))
        #expect(result.anchor?.face?.family == "Times New Roman", "\(result.note)")
    }

    @Test func darkPageIsFound() async {
        var page = DocsPage(paragraphs: [DocsPageLocateTests.first, DocsPageLocateTests.second])
        page.dark = true
        let result = await DocsCaretLocator.anchor(in: page.render(), paragraph: DocsPageLocateTests.second,
                                                   font: FontHint(pointSize: 14.66667))
        #expect(result.anchor != nil, "\(result.note)")
    }

    @Test func facesOrder() {
        let named = FontHint(family: "Georgia", name: "Georgia")
        #expect(DocsCaretLocator.faces(hint: named, preferred: nil).map(\.name) == ["Georgia"])
        let order = DocsCaretLocator.faces(hint: FontHint(pointSize: 14.67), preferred: DocsCaretLocator.fallbackFaces[1])
        #expect(order.first?.name == "Georgia")
        #expect(order[1].name == "ArialMT")
        #expect(order.count == DocsCaretLocator.fallbackFaces.count + 1)
    }
}
