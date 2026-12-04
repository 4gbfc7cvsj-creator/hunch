import CoreGraphics
import CoreText
import Testing
@testable import HunchScreen

// MARK: Spotting the hidden box

private let screen = [CGRect(x: 0, y: 0, width: 1376, height: 1032)]

@Test func chromeDocsStripIsTheHiddenBox() {
    // Chrome: a 625 x 1 pt strip at the page's top-left (AppKit y flipped from AX 77).
    #expect(DocsCanvas.isHiddenInputBox(urlHost: "docs.google.com", fieldFrame: CGRect(x: 240, y: 954, width: 625, height: 1),
                                        displays: screen))
}

@Test func safariDocsBoxOffEveryDisplayIsTheHiddenBox() {
    // Safari: AX y -9880, so far above the screen in AppKit space.
    #expect(DocsCanvas.isHiddenInputBox(urlHost: "docs.google.com", fieldFrame: CGRect(x: 0, y: 10894, width: 625, height: 18),
                                        displays: screen))
}

@Test func ordinaryDocsFieldsAreNotTheHiddenBox() {
    // The Gemini prompt box and the title field are normal, visible fields.
    #expect(!DocsCanvas.isHiddenInputBox(urlHost: "docs.google.com", fieldFrame: CGRect(x: 230, y: 80, width: 500, height: 24),
                                         displays: screen))
    #expect(!DocsCanvas.isHiddenInputBox(urlHost: "mail.google.com", fieldFrame: CGRect(x: 240, y: 954, width: 625, height: 1),
                                         displays: screen))
    #expect(!DocsCanvas.isHiddenInputBox(urlHost: "docs.google.com", fieldFrame: nil, displays: screen))
}

// MARK: Screen context (job 121)

@Test func docsBoxNeedsScreenContextForSuggestions() {
    #expect(!DocsCanvas.suggestionsAllowed(isDocsBox: true, screenContext: false))
    #expect(DocsCanvas.suggestionsAllowed(isDocsBox: true, screenContext: true))
}

@Test func settingsWarnsOnCanvasSitesWithoutScreenContext() {
    #expect(DocsCanvas.showsScreenContextWarning(site: "docs.google.com", screenContext: false))
    #expect(DocsCanvas.showsScreenContextWarning(site: "Slides.Google.com", screenContext: false))
    #expect(DocsCanvas.showsScreenContextWarning(site: "drawings.google.com", screenContext: false))
    #expect(!DocsCanvas.showsScreenContextWarning(site: "docs.google.com", screenContext: true))
    #expect(!DocsCanvas.showsScreenContextWarning(site: "mail.google.com", screenContext: false))
    #expect(!DocsCanvas.showsScreenContextWarning(site: nil, screenContext: false))
}

@Test func otherFieldsIgnoreScreenContextForSuggestions() {
    #expect(DocsCanvas.suggestionsAllowed(isDocsBox: false, screenContext: false))
    #expect(DocsCanvas.suggestionsAllowed(isDocsBox: false, screenContext: true))
}

// MARK: Braille support off

@Test func zeroWidthPlaceholderMeansBrailleIsOff() {
    #expect(DocsCanvas.isBrailleOff(before: "\u{200B}", after: "\u{200B}"))
    #expect(DocsCanvas.isBrailleOff(before: "\u{200B}\n", after: ""))
}

@Test func realTextOrAnEmptyBoxIsNotBrailleOff() {
    #expect(!DocsCanvas.isBrailleOff(before: "Typing here to see", after: ""))
    #expect(!DocsCanvas.isBrailleOff(before: "", after: ""))
    #expect(!DocsCanvas.isBrailleOff(before: "\u{200B}Hi", after: ""))
}

@Test func paragraphBeforeDropsEarlierParagraphsAndPlaceholders() {
    #expect(DocsCanvas.paragraphBefore("First paragraph.\nSecond one so\u{200B}") == "Second one so")
    #expect(DocsCanvas.paragraphBefore("Only line") == "Only line")
}

// MARK: Finding the caret's line

private func line(_ text: String, y: CGFloat) -> (text: String, rect: CGRect) {
    (text, CGRect(x: 300, y: y, width: CGFloat(text.count) * 7, height: 17))
}

@Test func caretLineIsTheOneEndingTheParagraph() {
    let paragraph = "Testing to see if this works in Docs when the line wraps onto a second line of text"
    let lines = [line("File Edit View Insert Format Tools", y: 120),
                 line("Testing to see if this works in Docs when the line wraps onto a", y: 300),
                 line("second line of text", y: 320)]
    let match = DocsCanvas.caretLine(paragraphBefore: paragraph, lines: lines)
    #expect(match?.rect.minY == 320)
    #expect(match?.text == "second line of text")
}

@Test func ocrSlipsStillMatch() {
    // OCR reads a letter wrong and drops a space; the user's own text is what comes back.
    let match = DocsCanvas.caretLine(paragraphBefore: "Typing ehere to see iwhatkadf",
                                     lines: [line("Typing ehere to see iwhatkadt", y: 300)])
    #expect(match?.text == "Typing ehere to see iwhatkadf")
}

@Test func twoLinesShowingTheSameEndingAreAmbiguous() {
    let lines = [line("thanks for the update", y: 300), line("thanks for the update", y: 400)]
    #expect(DocsCanvas.caretLine(paragraphBefore: "thanks for the update", lines: lines) == nil)
}

@Test func tooLittleTextDoesNotMatch() {
    #expect(DocsCanvas.caretLine(paragraphBefore: "Hi", lines: [line("Hi", y: 300)]) == nil)
}

@Test func unrelatedTextDoesNotMatch() {
    #expect(DocsCanvas.caretLine(paragraphBefore: "Testing to see if this works",
                                 lines: [line("Untitled document", y: 90), line("Share", y: 90)]) == nil)
}

@Test func aMatchThatStartsMidWordIsRejected() {
    // OCR only caught the end of the line: "ing to see if" would start inside "Testing".
    #expect(DocsCanvas.caretLine(paragraphBefore: "Testing to see if",
                                 lines: [line("ing to see if", y: 300)]) == nil)
}

// MARK: Placing the caret from an anchor

@Test func anchorPlacesTheCaretAfterNewlyTypedText() {
    let font = CTFontCreateWithName("ArialMT" as CFString, 14, nil)
    let anchor = DocsLineAnchor(startX: 300, baseline: 500, pointSize: 14, rightLimit: 900,
                                paragraph: "First line words\u{2009}second", lineText: "second")
    let caret = anchor.caret(paragraph: "First line words\u{2009}second line", font: font)
    let expected = 300 + CGFloat(TemplateMatch.lineWidth("second line", font: font))
    #expect(abs((caret?.minX ?? 0) - expected) < 0.01)
}

@Test func anchorLetsGoWhenTextBeforeTheLineChanges() {
    let font = CTFontCreateWithName("ArialMT" as CFString, 14, nil)
    let anchor = DocsLineAnchor(startX: 300, baseline: 500, pointSize: 14, rightLimit: 900,
                                paragraph: "First line words second", lineText: "second")
    #expect(anchor.caret(paragraph: "First LINE words second more", font: font) == nil)
}

@Test func anchorLetsGoPastTheRightLimit() {
    let font = CTFontCreateWithName("ArialMT" as CFString, 14, nil)
    let anchor = DocsLineAnchor(startX: 300, baseline: 500, pointSize: 14, rightLimit: 340,
                                paragraph: "Start", lineText: "Start")
    #expect(anchor.caret(paragraph: "Start typing a much longer line", font: font) == nil)
}

// MARK: Centered and right-aligned lines (job 72, Slides titles)

private var alignFont: CTFont { CTFontCreateWithName("ArialMT" as CFString, 28, nil) }
private func alignWidth(_ s: String) -> CGFloat { CGFloat(TemplateMatch.lineWidth(s, font: alignFont)) }

/// Two looks at a line that grew from `first` to `second`, its start moved by `shift` of the growth.
private func twoLooks(_ first: String, _ second: String, shift: CGFloat) -> (DocsLineAnchor, DocsLineAnchor) {
    let a = DocsLineAnchor(startX: 500, baseline: 700, pointSize: 28, rightLimit: 1400, paragraph: first, lineText: first)
    let grown = alignWidth(second) - alignWidth(first)
    let b = DocsLineAnchor(startX: 500 - shift * grown, baseline: 700, pointSize: 28, rightLimit: 1400,
                           paragraph: second, lineText: second)
    return (a, b)
}

@Test func twoLooksTellACenteredLine() {
    let (a, b) = twoLooks("Quarterly plan", "Quarterly plan for the team", shift: 0.5)
    #expect(DocsLineAnchor.inferAlignment(previous: a, current: b, measure: alignWidth) == .center)
}

@Test func twoLooksTellLeftAndRightLines() {
    let (a, b) = twoLooks("Quarterly plan", "Quarterly plan for the team", shift: 0)
    #expect(DocsLineAnchor.inferAlignment(previous: a, current: b, measure: alignWidth) == .left)
    let (c, d) = twoLooks("Quarterly plan", "Quarterly plan for the team", shift: 1)
    #expect(DocsLineAnchor.inferAlignment(previous: c, current: d, measure: alignWidth) == .right)
}

@Test func alignmentNeedsAChangeAndTheSameLine() {
    // A period: too small a change to tell.
    let (a, b) = twoLooks("Quarterly plan", "Quarterly plan.", shift: 0.5)
    #expect(DocsLineAnchor.inferAlignment(previous: a, current: b, measure: alignWidth) == nil)
    // A different line (text before it changed).
    let c = DocsLineAnchor(startX: 500, baseline: 700, pointSize: 28, rightLimit: 1400,
                           paragraph: "Intro Quarterly plan", lineText: "Quarterly plan")
    let d = DocsLineAnchor(startX: 400, baseline: 700, pointSize: 28, rightLimit: 1400,
                           paragraph: "Other Quarterly plan for the team", lineText: "Quarterly plan for the team")
    #expect(DocsLineAnchor.inferAlignment(previous: c, current: d, measure: alignWidth) == nil)
    // A shift that fits no alignment.
    let (e, f) = twoLooks("Quarterly plan", "Quarterly plan for the team", shift: 0.25)
    #expect(DocsLineAnchor.inferAlignment(previous: e, current: f, measure: alignWidth) == nil)
}

@Test func centeredAnchorKeepsTheLineCentered() {
    var anchor = DocsLineAnchor(startX: 500, baseline: 700, pointSize: 28, rightLimit: 1400,
                                paragraph: "Quarterly plan", lineText: "Quarterly plan")
    let center = 500 + alignWidth("Quarterly plan") / 2
    anchor.alignment = .center
    let caret = anchor.caret(paragraph: "Quarterly plan for the team", font: alignFont)
    let expected = center + alignWidth("Quarterly plan for the team") / 2
    #expect(abs((caret?.minX ?? 0) - expected) < 0.01)
    // Left-aligned (the default) runs on from the fitted start.
    anchor.alignment = .left
    let left = anchor.caret(paragraph: "Quarterly plan for the team", font: alignFont)
    #expect(abs((left?.minX ?? 0) - (500 + alignWidth("Quarterly plan for the team"))) < 0.01)
}

// MARK: Caret inside a paragraph (job 69)

@Test func paragraphAfterStopsAtTheLineBreak() {
    #expect(DocsCanvas.paragraphAfter(" more text\u{200B}\nNext paragraph") == " more text")
    #expect(DocsCanvas.paragraphAfter("") == "")
}

@Test func midLineCaretSplitsTheLineAtTheCaret() {
    let before = "Testing to see if this works in Docs when the line wraps onto a second"
    let after = " line of text"
    let lines = [line("Testing to see if this works in Docs when the line wraps onto a", y: 300),
                 line("second line of text", y: 320)]
    let match = DocsCanvas.caretLine(paragraphBefore: before, paragraphAfter: after, lines: lines)
    #expect(match?.rect.minY == 320)
    #expect(match?.before == "second")
    #expect(match?.after == " line of text")
}

@Test func midLineCaretOnTheFirstLine() {
    let before = "Testing to see"
    let after = " if this works in Docs when the line wraps onto a second line of text"
    let lines = [line("Testing to see if this works in Docs when the line wraps onto a", y: 300),
                 line("second line of text", y: 320)]
    let match = DocsCanvas.caretLine(paragraphBefore: before, paragraphAfter: after, lines: lines)
    #expect(match?.rect.minY == 300)
    #expect(match?.before == "Testing to see")
    #expect(match?.after == " if this works in Docs when the line wraps onto a")
}

@Test func midLineMatchToleratesOCRSlips() {
    let match = DocsCanvas.caretLine(paragraphBefore: "Typing ehere to", paragraphAfter: " see iwhatkadf",
                                     lines: [line("Typing ehere to see iwhatkadt", y: 300)])
    #expect(match?.before == "Typing ehere to")
    #expect(match?.after == " see iwhatkadf")
}

@Test func midLineWithNoMatchingLineIsNil() {
    #expect(DocsCanvas.caretLine(paragraphBefore: "Testing to", paragraphAfter: " see if this works",
                                 lines: [line("Untitled document", y: 90)]) == nil)
}

// MARK: Slides (job 72)

@Test func filmstripThumbnailLinesAreDropped() {
    // Live 2026-12-02: the title read the same in the 11 pt thumbnail as at 54 pt on the slide.
    let lines = [OCRLine(text: "for the next quarter", confidence: 1, rect: CGRect(x: 71, y: 225, width: 97, height: 11)),
                 OCRLine(text: "for the next quarter", confidence: 1, rect: CGRect(x: 399, y: 471, width: 478, height: 54))]
    let kept = DocsCanvas.linesTallEnough(lines, reportedSize: 69.33)
    #expect(kept.map(\.rect.height) == [54])
    #expect(DocsCanvas.caretLine(paragraphBefore: "Quarterly planning review for the next quarter",
                                 lines: kept.map { ($0.text, $0.rect) })?.rect.height == 54)
    // Without a reported size nothing is dropped; Docs' 11 pt keeps its 15 pt lines.
    #expect(DocsCanvas.linesTallEnough(lines, reportedSize: nil).count == 2)
    #expect(DocsCanvas.linesTallEnough([OCRLine(text: "x", confidence: 1, rect: CGRect(x: 0, y: 0, width: 9, height: 15))],
                                       reportedSize: 14.67).count == 1)
}

@Test func largeLinesGetCloseSizes() {
    #expect(DocsCaretLocator.sizesAroundLine(height: 18).isEmpty)
    let sizes = DocsCaretLocator.sizesAroundLine(height: 54)
    #expect(sizes.contains { abs($0 - 55.25) < 0.6 })
    #expect(zip(sizes, sizes.dropFirst()).allSatisfy { $1 / $0 < 1.03 })
}

@Test func slidesSiteIsTheHiddenBoxToo() {
    #expect(DocsCanvas.isHiddenInputBox(urlHost: "slides.google.com", fieldFrame: CGRect(x: 240, y: 954, width: 1, height: 1),
                                        displays: screen))
    #expect(!DocsCanvas.isHiddenInputBox(urlHost: "sheets.google.com", fieldFrame: CGRect(x: 240, y: 954, width: 1, height: 1),
                                         displays: screen))
}
