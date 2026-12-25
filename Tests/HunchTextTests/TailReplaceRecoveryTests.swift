import Testing
@testable import HunchText

@Suite struct TailReplaceRecoveryTests {
    let original = "see you tommorow"

    @Test func nothingLost() {
        #expect(TailReplaceRecovery.restore(original: original, deleted: "tommorow", typed: "tomorrow",
                                            now: original) == nil)
        #expect(TailReplaceRecovery.restore(original: original, deleted: "tommorow", typed: "tomorrow",
                                            now: "see you tomorrow") == nil)
    }

    @Test func deletedButNothingTyped() {
        let r = TailReplaceRecovery.restore(original: original, deleted: "tommorow", typed: "tomorrow", now: "see you ")
        #expect(r?.deleteCount == 0)
        #expect(r?.text == "tommorow")
    }

    @Test func someBackspacesOnly() {
        let r = TailReplaceRecovery.restore(original: original, deleted: "tommorow", typed: "tomorrow", now: "see you tomm")
        #expect(r?.deleteCount == 0)
        #expect(r?.text == "orow")
    }

    @Test func partOfTheNewTextTyped() {
        let r = TailReplaceRecovery.restore(original: original, deleted: "tommorow", typed: "tomorrow", now: "see you tomo")
        #expect(r?.deleteCount == 4)  // "tomo" typed after the deletes
        #expect(r?.text == "tommorow")
    }

    /// Counts are in characters: an emoji or a letter with a combining mark is one, whatever its UTF-16 length.
    @Test func emojiAndCombiningMarks() {
        let emoji = "nice 👍🏽 cafe"
        var r = TailReplaceRecovery.restore(original: emoji, deleted: "👍🏽 cafe", typed: "👍🏽 café", now: "nice ")
        #expect(r?.deleteCount == 0)
        #expect(r?.text == "👍🏽 cafe")
        // Part of the new text typed, ending in a combining mark: one character to take out per letter.
        let accented = "a cafe"
        r = TailReplaceRecovery.restore(original: accented, deleted: "cafe", typed: "cafe\u{0301}", now: "a caf")
        #expect(r?.deleteCount == 0 && r?.text == "e")
        r = TailReplaceRecovery.restore(original: "a café", deleted: "café", typed: "cafe", now: "a ca")
        #expect(r?.deleteCount == 0 && r?.text == "fé")
        r = TailReplaceRecovery.restore(original: "ok 😀", deleted: "😀", typed: "🙂 yes", now: "ok 🙂 y")
        #expect(r?.deleteCount == 3)  // "🙂", " ", "y"
        #expect(r?.text == "😀")
    }

    @Test func fieldChangedOtherwiseIsLeftAlone() {
        #expect(TailReplaceRecovery.restore(original: original, deleted: "tommorow", typed: "tomorrow",
                                            now: "see you later") == nil)
        #expect(TailReplaceRecovery.restore(original: original, deleted: "tommorow", typed: "tomorrow",
                                            now: "something else") == nil)
        #expect(TailReplaceRecovery.restore(original: original, deleted: "xyz", typed: "a", now: "see") == nil)
    }

    // MARK: After the wait timed out

    @Test func aTextStillChangingIsNotPutBack() {
        var settling = TailReplaceRecovery.Settling()
        let reads = [("see you ", 0), ("see you ", 0.3), ("see you tom", 0.45), ("see you tom", 0.8), ("see you tom", 0.9)]
        let settled = reads.map { settling.isSettled($0.0, at: $0.1) }
        // The host was still typing at 0.45: the wait starts over.
        #expect(settled == [false, false, false, false, true])
    }

    @Test func timeoutLandedLate() {
        #expect(TailReplaceRecovery.afterTimeout(original: original, deleted: "tommorow", typed: "tomorrow",
                                                 expected: "see you tomorrow", now: "see you tomorrow") == .landed)
        // A capped read window (400 characters) that starts later still ends the same.
        let long = String(repeating: "a", count: 500) + " see you "
        let expected = long + "tomorrow"
        #expect(TailReplaceRecovery.afterTimeout(original: long + "tommorow", deleted: "tommorow", typed: "tomorrow",
                                                 expected: expected, now: String(expected.suffix(400))) == .landed)
        // A short read is the field holding less text, not a later window: not landed.
        #expect(TailReplaceRecovery.afterTimeout(original: original, deleted: "tommorow", typed: "tomorrow",
                                                 expected: "see you tomorrow", now: "you tomorrow") != .landed)
    }

    @Test func timeoutHalfDonePutsBack() {
        #expect(TailReplaceRecovery.afterTimeout(original: original, deleted: "tommorow", typed: "tomorrow",
                                                 expected: "see you tomorrow", now: "see you tom")
                == .putBack(deleteCount: 0, text: "morow"))
        #expect(TailReplaceRecovery.afterTimeout(original: original, deleted: "tommorow", typed: "tomorrow",
                                                 expected: "see you tomorrow", now: "see you tomor")
                == .putBack(deleteCount: 5, text: "tommorow"))
    }

    @Test func timeoutUntouchedOrChangedIsLeft() {
        #expect(TailReplaceRecovery.afterTimeout(original: original, deleted: "tommorow", typed: "tomorrow",
                                                 expected: "see you tomorrow", now: original) == .leave)
        #expect(TailReplaceRecovery.afterTimeout(original: original, deleted: "tommorow", typed: "tomorrow",
                                                 expected: "see you tomorrow", now: "something else") == .leave)
    }
}
