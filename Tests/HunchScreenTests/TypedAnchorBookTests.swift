import CoreGraphics
import CoreText
import Testing
@testable import HunchScreen

private func anchor(_ start: CGFloat, _ baseline: CGFloat = 7) -> TypedTextAnchor {
    TypedTextAnchor(startOffset: start, baselineOffset: baseline, pointSize: 14)
}

@Suite struct TypedAnchorBookTests {
    private static func live(text: String, caret: CGFloat = 100, height: CGFloat = 56) -> TypedCaret {
        TypedCaret(look: TypedCaretLook(caretOffset: caret, baselineOffset: 20, pointSize: 15, rightLimitMargin: -2,
                                        hostCaret: false, lineStart: nil),
                   text: text, fieldHeight: height)
    }

    /// Between looks the caret moves by what was typed or deleted at the end of the text.
    @Test func liveCaretFollowsTypingAndDeleting() throws {
        let font = CTFontCreateUIFontForLanguage(.system, 15, nil)!
        let frame = CGRect(x: 500, y: 300, width: 400, height: 56)
        let c = Self.live(text: "see you")
        let same = try #require(c.caret(before: "see you", fieldFrame: frame, font: font))
        #expect(same.minX == 600)
        #expect(abs(same.minY + CTFontGetDescent(font) - 320) < 0.01)
        let typed = try #require(c.caret(before: "see you soon", fieldFrame: frame, font: font))
        #expect(abs(typed.minX - (600 + TemplateMatch.lineWidth(" soon", font: font))) < 0.01)
        let deleted = try #require(c.caret(before: "see y", fieldFrame: frame, font: font))
        #expect(abs(deleted.minX - (600 - TemplateMatch.lineWidth("ou", font: font))) < 0.01)
    }

    /// The look no longer places the caret: the field rewrapped (grew), a line break was typed, the
    /// text changed before its end, or the caret ran past the line's right limit.
    @Test func liveCaretStopsWhereTheLookNoLongerHolds() {
        let font = CTFontCreateUIFontForLanguage(.system, 15, nil)!
        let frame = CGRect(x: 500, y: 300, width: 400, height: 56)
        let c = Self.live(text: "see you", caret: 380)
        #expect(c.caret(before: "see you", fieldFrame: CGRect(x: 500, y: 300, width: 400, height: 78), font: font) == nil)
        #expect(c.caret(before: "see you\nok", fieldFrame: frame, font: font) == nil)
        #expect(c.caret(before: "sea you", fieldFrame: frame, font: font) == nil)
        #expect(c.caret(before: "see you", fieldFrame: frame, font: font) != nil)
        #expect(c.caret(before: "see you tomorrow", fieldFrame: frame, font: font) == nil, "past the right limit")
    }

    @Test func firstLookIsAdoptedAndSmallMovesRefine() {
        var book = TypedAnchorBook<String>()
        do { let r = book.noteFound(anchor(0.5), for: "chrome"); #expect(r) }
        #expect(book.anchor(for: "chrome") == anchor(0.5))
        do { let r = book.noteFound(anchor(0.5), for: "chrome"); #expect(!r) }
        do { let r = book.noteFound(anchor(1.5), for: "chrome"); #expect(r) }
        #expect(book.anchor(for: "chrome") == anchor(1.5))
        #expect(book.anchor(for: "other") == nil)
    }

    /// Live in Chrome: one look matched 773 pt to the right; the ghost must not jump there.
    @Test func aJumpNeedsTwoLooksInARow() {
        var book = TypedAnchorBook<String>()
        book.noteFound(anchor(0.5), for: "k")
        do { let r = book.noteFound(anchor(773.5), for: "k"); #expect(!r) }
        #expect(book.anchor(for: "k") == anchor(0.5))
        // Back at the known spot: the stray candidate is dropped.
        book.noteFound(anchor(0.5), for: "k")
        do { let r = book.noteFound(anchor(773.5), for: "k"); #expect(!r) }
        do { let r = book.noteFound(anchor(774), for: "k"); #expect(r) }
        #expect(book.anchor(for: "k") == anchor(774))
    }

    @Test func forgottenOnlyAfterRepeatedMisses() {
        var book = TypedAnchorBook<String>()
        book.noteFound(anchor(0.5), for: "k")
        do { let r = book.noteMissed(for: "k"); #expect(!r) }
        do { let r = book.noteMissed(for: "k"); #expect(!r) }
        book.noteFound(anchor(0.5), for: "k")   // a hit resets the count
        do { let r = book.noteMissed(for: "k"); #expect(!r) }
        do { let r = book.noteMissed(for: "k"); #expect(!r) }
        do { let r = book.noteMissed(for: "k"); #expect(r) }
        #expect(book.anchor(for: "k") == nil)
        do { let r = book.noteMissed(for: "k"); #expect(!r) }
    }

    @Test func placeableAtAnyLength() {
        #expect(TypedTextAnchor.isPlaceable(before: "n"))
        #expect(TypedTextAnchor.isPlaceable(before: "台"))
        #expect(!TypedTextAnchor.isPlaceable(before: ""))
        #expect(!TypedTextAnchor.isPlaceable(before: "a\nb"))
        #expect(!TypedTextAnchor.isEligible(before: "no"))
        #expect(TypedTextAnchor.isEligible(before: "first line\nand more"))
        #expect(!TypedTextAnchor.isEligible(before: "first line\n"))
    }
}
