import Testing
@testable import HunchText

struct AcceptedTextTests {
    let accepted = "the next i is capitalized"

    @Test func prefix() {
        #expect(AcceptedText.prefixCount(before: accepted, accepted: accepted) == accepted.count)
        #expect(AcceptedText.prefixCount(before: accepted + ". i ", accepted: accepted) == accepted.count)
        #expect(AcceptedText.prefixCount(before: "the next\u{00A0}i is capitalized. ", accepted: accepted) == accepted.count)
        #expect(AcceptedText.prefixCount(before: "the next i is capital", accepted: accepted) == nil)  // deleted
        #expect(AcceptedText.prefixCount(before: "a different text altogether here", accepted: accepted) == nil)
    }

    @Test func typedAfter() {
        #expect(!AcceptedText.typedAfter(before: accepted, accepted: accepted))
        #expect(!AcceptedText.typedAfter(before: accepted + ". ", accepted: accepted))
        #expect(AcceptedText.typedAfter(before: accepted + ". i ", accepted: accepted))
    }

    /// The words of a taken suggestion settle without a look; the user's next word is fixed.
    @Test func spanLooksOnlyAfterTheSuggestion() {
        var span = UnsettledSpan<Int>()
        let typed = "see you "
        _ = span.read(field: 1, before: typed) { _ in nil }
        let taken = typed + "on teh"  // the model's words (a made-up slip to prove they are skipped)
        var looked: [String] = []
        let before = taken + " and teh "
        _ = span.read(field: 1, before: before, settledThrough: taken.count) { stem in looked.append(stem); return nil }
        #expect(looked == [taken + " and ", before])
    }
}
