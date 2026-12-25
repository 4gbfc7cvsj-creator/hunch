import Testing
@testable import HunchText

/// One visible Strong correction per pause (`docs/features/strong-rescan.md`).
struct SettledRereadTests {
    private let typed = "its realy hard to see"
    private let fixed = "its really hard to see"

    private func settled() -> SettledReread<Int> {
        var s = SettledReread<Int>()
        s.passApplied(field: 1, original: typed, fresh: typed, after: fixed)
        return s
    }

    @Test func ownCorrectionStartsNoReread() {
        // An open sentence is sent again even when it is just as the last pass left it.
        #expect(RewriteTarget.find(before: fixed + " ", checked: fixed + " ") != nil)
        #expect(settled().holds(field: 1, before: fixed))
        #expect(!SettledReread<Int>().holds(field: 1, before: fixed))
    }

    @Test func typingOrDeletingStartsOneAgain() {
        #expect(!settled().holds(field: 1, before: fixed + " "))
        #expect(!settled().holds(field: 1, before: fixed + " it"))
        #expect(!settled().holds(field: 1, before: String(fixed.dropLast())))
    }

    @Test func wordsTypedDuringThePassAreReread() {
        var s = settled()
        s.passApplied(field: 1, original: typed, fresh: typed + " teh", after: fixed + " teh")
        #expect(!s.holds(field: 1, before: fixed + " teh"))
    }

    @Test func anotherOwnEditKeepsItSettled() {
        var s = settled()
        s.ownEdit(field: 1, before: fixed, after: typed)  // Command+Z
        #expect(s.holds(field: 1, before: typed))
        // An instant fix of newly typed words is not settled text.
        s.ownEdit(field: 1, before: typed + " teh ", after: typed + " the ")
        #expect(!s.holds(field: 1, before: typed + " the "))
    }

    @Test func theHostsQuotesAreNoTyping() {
        var s = SettledReread<Int>()
        s.passApplied(field: 1, original: "its hard", fresh: "its hard", after: "it's hard")
        #expect(s.holds(field: 1, before: "it’s hard"))
    }

    @Test func aLongFieldsWindowMayStartElsewhere() {
        let long = String(repeating: "word ", count: 800)
        var s = SettledReread<Int>()
        s.passApplied(field: 1, original: long + typed, fresh: long + typed, after: long + fixed)
        #expect(s.holds(field: 1, before: String((long + fixed).dropFirst())))
        #expect(!s.holds(field: 1, before: String((long + fixed + " a").dropFirst(3))))
    }

    @Test func anotherFieldOrAResetIsNotSettled() {
        var s = settled()
        #expect(!s.holds(field: 2, before: fixed))
        s.reset()
        #expect(!s.holds(field: 1, before: fixed))
    }
}
