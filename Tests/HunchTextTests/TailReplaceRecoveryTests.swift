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

    @Test func fieldChangedOtherwiseIsLeftAlone() {
        #expect(TailReplaceRecovery.restore(original: original, deleted: "tommorow", typed: "tomorrow",
                                            now: "see you later") == nil)
        #expect(TailReplaceRecovery.restore(original: original, deleted: "tommorow", typed: "tomorrow",
                                            now: "something else") == nil)
        #expect(TailReplaceRecovery.restore(original: original, deleted: "xyz", typed: "a", now: "see") == nil)
    }
}
