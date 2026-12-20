import Testing
@testable import HunchText

/// Strong's reread against a host that rewrites what Hunch types (`RewriteEchoGuard`): where a pass's later
/// changes are kept, and pairing the field's words with what Hunch typed. The loop itself:
/// `RewriteEchoGuardTests` in FieldMarksTests.
struct RewriteEchoGuardPlacesAndPairsTests {
    /// An edit of `original` at its UTF-16 offset in `text`.
    private func edit(_ original: String, _ replacement: String, in text: String, kind: RewriteEdit.Kind = .word) -> RewriteEdit {
        let r = text.range(of: original)!
        let lo = text.utf16.distance(from: text.utf16.startIndex, to: r.lowerBound)
        return RewriteEdit(range: lo..<(lo + original.utf16.count), original: original, replacement: replacement, kind: kind)
    }

    @Test func hostFormIsNotTurnedBack() {
        // Hunch typed "dont" → "don't"; the host made it "don’t". Turning the host's form back would loop.
        var guardian = RewriteEchoGuard()
        let head = "Hi. "
        guardian.noteApplied([edit("dont", "don't", in: "Hi. I dont know")], head: head, typed: "I don't know")
        let field = "Hi. I don’t know"
        guardian.noteRead(field)
        #expect(guardian.hostForms.contains(.init(seen: "don’t", typed: "don't")))
        #expect(!guardian.allows(edit("don’t", "don't", in: field, kind: .punctuation)))
        // Another change in the same words still goes in.
        #expect(guardian.allows(edit("know", "knew", in: field)))
    }

    /// Review 5 A1: a later change in a pass whose earlier change made the text longer sits further on in the
    /// field the next pass reads; the backstop must find it there.
    @Test func laterChangeIsKeptAtItsPlaceAfterThePass() {
        var guardian = RewriteEchoGuard()
        let read = "teh cat and teh dog"
        let first = edit("teh cat", "the big cat", in: read)  // +4
        let second = RewriteEdit(range: 12..<15, original: "teh", replacement: "the", kind: .word)
        #expect(read.utf16.count == 19 && Array(read)[12..<15] == ["t", "e", "h"])
        guardian.noteApplied([second, first], head: "", typed: "the big cat and the dog")
        // Something put the second "teh" back; in the field as it is now it starts 4 further on. (Not read:
        // the backstop alone, without a host form.)
        let now = "the big cat and teh dog"
        let again = RewriteEdit(range: 16..<19, original: "teh", replacement: "the", kind: .word)
        #expect(Array(now)[16..<19] == ["t", "e", "h"])
        #expect(!guardian.allows(again))
        // The first change, at the start, is unmoved.
        #expect(!guardian.allows(first))
    }

    @Test func shiftCountsUTF16() {
        var guardian = RewriteEchoGuard()
        // "😀" is two UTF-16 units: the later change moves by 2, not 1.
        let first = RewriteEdit(range: 0..<1, original: ":", replacement: "😀", kind: .punctuation)
        let second = RewriteEdit(range: 2..<5, original: "teh", replacement: "the", kind: .word)
        guardian.noteApplied([first, second], head: "", typed: "😀 the")
        #expect(!guardian.allows(RewriteEdit(range: 3..<6, original: "teh", replacement: "the", kind: .word)))
        #expect(guardian.allows(RewriteEdit(range: 2..<5, original: "teh", replacement: "the", kind: .word)))
    }

    /// Review 5 A5: a host that splits a word must not pair every word after it with the wrong one.
    @Test func splitWordDoesNotMisalignTheRest() {
        var guardian = RewriteEchoGuard()
        guardian.noteApplied([], head: "", typed: "cannot meet you there today")
        // The host split "cannot", and the writer typed on.
        guardian.noteRead("can not meet you there today and")
        #expect(guardian.hostForms.isEmpty)
        // So turning a word back into what Hunch typed is still allowed.
        #expect(guardian.allows(RewriteEdit(range: 8..<12, original: "meet", replacement: "not", kind: .word)))
    }

    @Test func closePairsAreRecordedEvenWithWordsTypedAfter() {
        var guardian = RewriteEchoGuard()
        guardian.noteApplied([], head: "", typed: "I dont -- know")
        guardian.noteRead("I don’t — know what")
        #expect(guardian.hostForms == [.init(seen: "don’t", typed: "dont"), .init(seen: "—", typed: "--")])
    }

    @Test func exactCountsBelieveEveryPair() {
        var guardian = RewriteEchoGuard()
        guardian.noteApplied([], head: "", typed: "omw home")
        guardian.noteRead("coming home")
        #expect(guardian.hostForms == [.init(seen: "coming", typed: "omw")])
    }

    @Test func headMustStillBeThere() {
        var guardian = RewriteEchoGuard()
        guardian.noteApplied([], head: "Hello ", typed: "dont")
        guardian.noteRead("Goodbye don’t")
        #expect(guardian.hostForms.isEmpty)
        // Read once: a later read compares nothing.
        guardian.noteRead("Hello don’t")
        #expect(guardian.hostForms.isEmpty)
    }

    @Test func hostFormsAreCapped() {
        var guardian = RewriteEchoGuard()
        for i in 0..<(RewriteEchoGuard.limit + 50) {
            guardian.noteApplied([], head: "", typed: "word\(i)")
            guardian.noteRead("Word\(i)")
        }
        #expect(guardian.hostForms.count <= RewriteEchoGuard.limit)
        // The newest is kept, the oldest forgotten.
        let last = RewriteEchoGuard.limit + 49
        #expect(guardian.hostForms.contains(.init(seen: "Word\(last)", typed: "word\(last)")))
        #expect(!guardian.hostForms.contains(.init(seen: "Word0", typed: "word0")))
    }

    @Test func closeness() {
        #expect(RewriteEchoGuard.close("dont", "don’t"))
        #expect(RewriteEchoGuard.close("teh", "the"))
        #expect(RewriteEchoGuard.close("Hello", "hello,"))
        #expect(RewriteEchoGuard.close("recieve", "receive"))
        #expect(!RewriteEchoGuard.close("cannot", "can"))
        #expect(!RewriteEchoGuard.close("meet", "not"))
    }
}
