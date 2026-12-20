import CoreGraphics
import CoreText
import Foundation
import HunchCore
import Testing
@testable import HunchScreen

private func system(_ size: CGFloat) -> CTFont { CTFontCreateUIFontForLanguage(.system, size, nil)! }

/// Where the ghost goes in a field that reports no text positions, a Docs page, and an empty field.
struct CaretPlacementTests {
    private let app = AppIdentity(bundleID: "com.example.browser", pid: 42, localizedName: "Browser")
    private let field = FieldID(pid: 42, elementHash: 1, generation: 1)
    private let frame = CGRect(x: 100, y: 100, width: 400, height: 30)

    private func context(_ before: String, after: String = "", selection: Int = 0, marked: Bool = false) -> TextContext {
        TextContext(app: app, field: field, before: before, after: after, selectionLength: selection,
                    hasMarkedText: marked, contentSignature: 1)
    }

    private func estimate(frame: CGRect? = nil, quality: GeometryQuality = .estimated, font: FontHint? = nil) -> CaretGeometry {
        CaretGeometry(caretRect: CGRect(x: 102, y: 105, width: 1, height: 16), fieldFrame: frame ?? self.frame,
                      font: font, quality: quality)
    }

    private func placement(live: TypedCaret? = nil, anchor: TypedTextAnchor? = nil, docs: DocsLineAnchor? = nil,
                           isDocsBox: Bool = false, midParagraph: Bool = true, covers: Bool = false) -> CaretPlacement {
        CaretPlacement(live: live, anchor: anchor, docsAnchor: docs, isDocsBox: isDocsBox,
                       docsMidParagraph: midParagraph, estimateCoversText: covers, font: { _, size in system(size) })
    }

    private func look(text: String, caretOffset: CGFloat, size: CGFloat = 15, height: CGFloat = 30) -> TypedCaret {
        TypedCaret(look: TypedCaretLook(caretOffset: caretOffset, baselineOffset: 8, pointSize: size,
                                        rightLimitMargin: -2, hostCaret: true, lineStart: nil),
                   text: text, fieldHeight: height)
    }

    // MARK: canPlace

    @Test func placesOnlyAnEstimateAtTheEndOfTypedText() {
        #expect(CaretPlacement.canPlace(estimate(), context: context("hello")))
        #expect(!CaretPlacement.canPlace(estimate(quality: .exact), context: context("hello")))
        #expect(!CaretPlacement.canPlace(estimate(), context: context("hello", after: " world")))
        #expect(!CaretPlacement.canPlace(estimate(), context: context("hello", selection: 2)))
        #expect(!CaretPlacement.canPlace(estimate(), context: context("hello", marked: true)))
        #expect(!CaretPlacement.canPlace(estimate(), context: context("hello\n")))
        #expect(!CaretPlacement.canPlace(estimate(), context: context("")))
        var noFrame = estimate()
        noFrame.fieldFrame = nil
        #expect(!CaretPlacement.canPlace(noFrame, context: context("hello")))
    }

    // MARK: anchored

    @Test func theFieldsOwnLookPlacesTheCaret() {
        let out = placement(live: look(text: "hello", caretOffset: 50)).anchored(estimate(), context: context("hello"))
        #expect(out.quality == .derived)
        #expect(out.caretRect.minX == 150)
        #expect(out.font?.pointSize == 15)
    }

    @Test func theLookMovesByWhatWasTypedSince() {
        let out = placement(live: look(text: "hello", caretOffset: 50)).anchored(estimate(), context: context("hello there"))
        let width = CGFloat(TemplateMatch.lineWidth(" there", font: system(15)))
        #expect(out.quality == .derived)
        #expect(abs(out.caretRect.minX - (150 + width)) < 0.01)
    }

    @Test func savedLineStartPlacesTheCaretWithoutALook() {
        let anchor = TypedTextAnchor(startOffset: 10, baselineOffset: 8, pointSize: 13)
        let out = placement(anchor: anchor).anchored(estimate(), context: context("hello"))
        let width = CGFloat(TemplateMatch.lineWidth("hello", font: system(13)))
        #expect(out.quality == .derived)
        #expect(abs(out.caretRect.minX - (110 + width)) < 0.01)
        #expect(out.font?.pointSize == 13)
    }

    @Test func aLookThatNoLongerHoldsFallsBackToTheLineStart() {
        // The field grew a line since the look: its caret no longer says anything.
        let anchor = TypedTextAnchor(startOffset: 10, baselineOffset: 8, pointSize: 13)
        let out = placement(live: look(text: "hello", caretOffset: 50, height: 48), anchor: anchor)
            .anchored(estimate(), context: context("hello"))
        #expect(out.font?.pointSize == 13)
    }

    @Test func lineStartPlacesOnlyOneLine() {
        let anchor = TypedTextAnchor(startOffset: 10, baselineOffset: 8, pointSize: 13)
        let geometry = estimate()
        #expect(placement(anchor: anchor).anchored(geometry, context: context("first\nhello")) == geometry)
    }

    @Test func nothingToPlaceWithLeavesTheEstimate() {
        let geometry = estimate()
        #expect(placement().anchored(geometry, context: context("hello")) == geometry)
        #expect(placement(live: look(text: "hello", caretOffset: 50)).anchored(estimate(quality: .exact),
                                                                             context: context("hello")).quality == .exact)
    }

    // MARK: placed

    @Test func anEstimateOverTypedTextIsNowhere() {
        let out = placement(covers: true).placed(estimate(), context: context("hello"))
        #expect(CaretPlacement.isNowhere(out))
        #expect(out.fieldFrame == frame)
        #expect(placement(covers: false).placed(estimate(), context: context("hello")) == estimate())
    }

    @Test func aPlacedCaretIsNeverNowhere() {
        let out = placement(live: look(text: "hello", caretOffset: 50), covers: true).placed(estimate(), context: context("hello"))
        #expect(out.quality == .derived)
    }

    @Test func anExactCaretIsLeftAlone() {
        let exact = estimate(quality: .exact)
        #expect(placement(covers: true).placed(exact, context: context("hello")) == exact)
    }

    // MARK: Docs

    private func docsLine(_ paragraph: String) -> DocsLineAnchor {
        DocsLineAnchor(startX: 200, baseline: 500, pointSize: 11, rightLimit: 900, paragraph: paragraph, lineText: paragraph)
    }

    @Test func docsIsNowhereUntilItsLineIsFound() {
        let out = placement(isDocsBox: true).placed(estimate(), context: context("hello"))
        #expect(CaretPlacement.isNowhere(out))
    }

    @Test func docsPlacesTheCaretOnTheLineFound() {
        let line = docsLine("hello")
        let out = placement(docs: line, isDocsBox: true).placed(estimate(), context: context("hello", after: "\n"))
        let width = CGFloat(TemplateMatch.lineWidth("hello", font: system(11)))
        #expect(out.quality == .derived)
        #expect(abs(out.caretRect.minX - (200 + width)) < 0.01)
        #expect(out.fieldFrame == line.columnFrame)
        #expect(out.lineStartX == nil)
        #expect(out.font?.family == "Arial")
    }

    @Test func docsMidParagraphNeedsTheSwitch() {
        let line = docsLine("hello")
        let mid = context("hello", after: " world")
        #expect(placement(docs: line, isDocsBox: true, midParagraph: true).placed(estimate(), context: mid).quality == .derived)
        #expect(CaretPlacement.isNowhere(placement(docs: line, isDocsBox: true, midParagraph: false)
            .placed(estimate(), context: mid)))
        // Docs' zero-width space before the line break is still the paragraph's end.
        #expect(placement(docs: line, isDocsBox: true, midParagraph: false)
            .placed(estimate(), context: context("hello", after: "\u{200B}\n")).quality == .derived)
    }

    @Test func docsSelectionOrChangedLineIsNowhere() {
        let line = docsLine("hello")
        #expect(CaretPlacement.isNowhere(placement(docs: line, isDocsBox: true)
            .placed(estimate(), context: context("hello", selection: 3))))
        // Found as the second line of "other words": the text before that line changed since.
        let second = DocsLineAnchor(startX: 200, baseline: 500, pointSize: 11, rightLimit: 900,
                                    paragraph: "other words", lineText: "words")
        #expect(CaretPlacement.isNowhere(placement(docs: second, isDocsBox: true)
            .placed(estimate(), context: context("hello"))))
    }

    @Test func docsFaceKeepsAReportedFaceElseTheFittedOneElseArial() {
        let named = estimate(font: FontHint(family: "Georgia", name: "Georgia", pointSize: 30))
        #expect(CaretPlacement.docsFace(named, size: 11).name == "Georgia")
        #expect(CaretPlacement.docsFace(named, size: 11).pointSize == 11)
        let fitted = FontHint(family: "Roboto", name: "Roboto-Regular")
        #expect(CaretPlacement.docsFace(estimate(), size: 11, fitted: fitted).name == "Roboto-Regular")
        #expect(CaretPlacement.docsFace(estimate(), size: 11).name == "ArialMT")
        #expect(CaretPlacement.docsFace(estimate(), size: 11).sizeFactor == 1)
    }

    // MARK: Empty fields (dictation's effect)

    @Test func anEmptyFieldUsesWhereThisAppsTextStarts() {
        let start = EmptyFieldStart(left: 8, top: 6, caretHeight: 16)
        let out = placement().effect(estimate(), context: context("")) { _ in start }
        #expect(out.quality == .derived)
        #expect(out.caretRect == start.caret(in: frame))
        #expect(out.lineStartX == 108)
    }

    @Test func emptyFieldStartOnlyForAnEmptyFieldWithAnEstimate() {
        let start = EmptyFieldStart(left: 8, top: 6, caretHeight: 16)
        #expect(placement().effect(estimate(), context: context("hi")) { _ in start } == estimate())
        #expect(placement().effect(estimate(), context: context("", after: "x")) { _ in start } == estimate())
        #expect(placement().effect(estimate(quality: .exact), context: context("")) { _ in start }
            == estimate(quality: .exact))
        #expect(placement().effect(estimate(), context: context("", after: "\n")) { _ in start }.quality == .derived)
        // Learned in a bigger field: doesn't fit this one.
        let tall = EmptyFieldStart(left: 8, top: 20, caretHeight: 16)
        #expect(placement().effect(estimate(), context: context("")) { _ in tall } == estimate())
        #expect(placement().effect(estimate(), context: context("")) { _ in nil } == estimate())
    }

    @Test func docsNeverUsesAnEmptyFieldStart() {
        let start = EmptyFieldStart(left: 8, top: 6, caretHeight: 16)
        let out = placement(isDocsBox: true).effect(estimate(), context: context("")) { _ in start }
        #expect(CaretPlacement.isNowhere(out))
    }
}

/// When to look on screen for a caret nothing else places.
struct LookScheduleTests {
    @Test func firstLookIsRightAway() {
        #expect(LookSchedule.delay(sinceLastLook: nil, placed: false, hasLiveLook: false, misses: 0, sinceTyped: nil) == .zero)
    }

    @Test func unplacedLooksKeepTheMinimumGap() {
        #expect(LookSchedule.delay(sinceLastLook: .milliseconds(100), placed: false, hasLiveLook: false, misses: 0,
                                   sinceTyped: nil) == .milliseconds(50))
        #expect(LookSchedule.delay(sinceLastLook: .milliseconds(200), placed: false, hasLiveLook: false, misses: 0,
                                   sinceTyped: nil) == .zero)
        // A saved line start places it, but no look of this field yet: still the short gap.
        #expect(LookSchedule.delay(sinceLastLook: .milliseconds(100), placed: true, hasLiveLook: false, misses: 0,
                                   sinceTyped: nil) == .milliseconds(50))
    }

    @Test func placedByALookRelooksAtTheRelocateInterval() {
        #expect(LookSchedule.delay(sinceLastLook: .milliseconds(500), placed: true, hasLiveLook: true, misses: 0,
                                   sinceTyped: nil) == .milliseconds(1000))
        #expect(LookSchedule.delay(sinceLastLook: .seconds(2), placed: true, hasLiveLook: true, misses: 0,
                                   sinceTyped: nil) == .zero)
    }

    @Test func twoMissesSlowTheLooksDown() {
        #expect(LookSchedule.delay(sinceLastLook: .milliseconds(500), placed: false, hasLiveLook: false, misses: 1,
                                   sinceTyped: nil) == .zero)
        #expect(LookSchedule.delay(sinceLastLook: .milliseconds(500), placed: false, hasLiveLook: false, misses: 2,
                                   sinceTyped: nil) == .milliseconds(1000))
    }

    @Test func waitsForTheTextToSitStill() {
        #expect(LookSchedule.delay(sinceLastLook: nil, placed: false, hasLiveLook: false, misses: 0,
                                   sinceTyped: .milliseconds(50)) == .milliseconds(70))
        #expect(LookSchedule.delay(sinceLastLook: .milliseconds(100), placed: false, hasLiveLook: false, misses: 0,
                                   sinceTyped: .milliseconds(100)) == .milliseconds(50))
        #expect(LookSchedule.delay(sinceLastLook: nil, placed: false, hasLiveLook: false, misses: 0,
                                   sinceTyped: .milliseconds(200)) == .zero)
    }

    @Test func docsLooksAgainSoonerUntilTheAlignmentIsKnown() {
        #expect(LookSchedule.docsLookDue(sinceLastLook: nil, settled: true))
        #expect(!LookSchedule.docsLookDue(sinceLastLook: .seconds(1), settled: false))
        #expect(LookSchedule.docsLookDue(sinceLastLook: .seconds(2), settled: false))
        #expect(!LookSchedule.docsLookDue(sinceLastLook: .seconds(3), settled: true))
        #expect(LookSchedule.docsLookDue(sinceLastLook: .seconds(4), settled: true))
    }
}
