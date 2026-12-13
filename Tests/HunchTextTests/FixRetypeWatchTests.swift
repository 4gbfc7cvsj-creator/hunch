import Testing
@testable import HunchText

// Deleting a fixed word and typing it back as it was typed is a deliberate rejection, anywhere the fix
// is still tracked: the last word or one far back in the line, an instant fix or a reread's change,
// right away or after more typing (the TextEdit hand test, 2026-12-12).

private func recorded(_ original: String, _ replacement: String, anchor: String, id: Int = 1,
                      automatic: Bool = true) -> RecordedFix {
    RecordedFix(id: id, original: original, replacement: replacement, span: replacement, anchor: anchor,
                automatic: automatic)
}

struct FixRetypeWatchTests {
    @Test func deleteTheFixAndTheNextWordThenRetype() {
        var w = FixRetypeWatch<Int>()
        let stem = "keep them separate from us "
        w.edited(field: 1, fix: recorded("tommorow", "tomorrow", anchor: stem))
        #expect(w.update(field: 1, before: stem + "tomorro").isEmpty)  // deleting
        #expect(w.update(field: 1, before: stem).isEmpty)
        #expect(w.update(field: 1, before: stem + "tommorow").isEmpty)  // may still be typing
        #expect(w.pending(field: 1) == ["tommorow"])
        let r = w.update(field: 1, before: stem + "tommorow ")
        #expect(r.map(\.original) == ["tommorow"])
        #expect(r.first?.replacement == "tomorrow")
        #expect(w.isEmpty)
    }

    @Test func retypedBackInTheLineCountsAtOnce() {
        var w = FixRetypeWatch<Int>()
        w.edited(field: 1, fix: recorded("definately", "definitely", anchor: "she will "))
        #expect(w.update(field: 1, before: "she will definitel", after: " come but the food").isEmpty)
        #expect(w.update(field: 1, before: "she will ", after: " come but the food").isEmpty)
        let r = w.update(field: 1, before: "she will definately", after: " come but the food")
        #expect(r.map(\.original) == ["definately"])
    }

    @Test func leavingRightAfterTheRetypedWordCounts() {
        var w = FixRetypeWatch<Int>()
        w.edited(field: 1, fix: recorded("recieve", "receive", anchor: "you will "))
        _ = w.update(field: 1, before: "you will ")
        #expect(w.update(field: 1, before: "you will recieve").isEmpty)
        #expect(w.leave().map(\.original) == ["recieve"])
    }

    @Test func sendingRightAfterTheRetypedWordCounts() {
        var w = FixRetypeWatch<Int>()
        w.edited(field: 1, fix: recorded("recieve", "receive", anchor: "you will "))
        _ = w.update(field: 1, before: "you will rec")
        _ = w.update(field: 1, before: "you will recieve")
        #expect(w.update(field: 1, before: "").map(\.original) == ["recieve"])
    }

    @Test func aReadShowingTheWordWithoutADeletionIsNoRejection() {
        // A read lagging behind the fix shows the word as typed: not a retype.
        var w = FixRetypeWatch<Int>()
        w.edited(field: 1, fix: recorded("teh", "the", anchor: "I like "))
        #expect(w.update(field: 1, before: "I like teh cat").isEmpty)
        #expect(w.update(field: 1, before: "I like the cat").isEmpty)  // the fix is there after all
        #expect(w.isEmpty)
    }

    @Test func anotherWordInItsPlaceIsNoRejection() {
        var w = FixRetypeWatch<Int>()
        w.edited(field: 1, fix: recorded("tommorow", "tomorrow", anchor: "see you "))
        _ = w.update(field: 1, before: "see you ")
        #expect(w.update(field: 1, before: "see you later ").isEmpty)
        #expect(w.isEmpty)
        #expect(w.leave().isEmpty)
    }

    @Test func theFixTypedBackIsNoRejection() {
        var w = FixRetypeWatch<Int>()
        w.edited(field: 1, fix: recorded("tommorow", "tomorrow", anchor: "see you "))
        _ = w.update(field: 1, before: "see you tom")
        #expect(w.update(field: 1, before: "see you tomorrow ").isEmpty)
        #expect(w.isEmpty)
    }

    @Test func aRereadsSpanTypedBackCounts() {
        var w = FixRetypeWatch<Int>()
        w.edited(field: 1, fix: recorded("becuase mnoday", "because monday", anchor: "we left "))
        _ = w.update(field: 1, before: "we left because m")
        _ = w.update(field: 1, before: "we left becuase mnoday")
        let r = w.update(field: 1, before: "we left becuase mnoday was")
        #expect(r.map(\.original) == ["becuase mnoday"])
    }

    @Test func onlyTheChangedWordOfASpanWaits() {
        var w = FixRetypeWatch<Int>()
        w.edited(field: 1, fix: recorded("and nata", "and that", anchor: "bread "))
        _ = w.update(field: 1, before: "bread and th")
        _ = w.update(field: 1, before: "bread and nata")
        #expect(w.pending(field: 1) == ["nata"])
    }

    @Test func capitalsOnlyAreNotWatched() {
        var w = FixRetypeWatch<Int>()
        w.edited(field: 1, fix: recorded("monday", "Monday", anchor: "see you "))
        #expect(w.isEmpty)
    }

    @Test func deletedBackPastTheAnchorWaitsForItsReturn() {
        var w = FixRetypeWatch<Int>()
        let stem = "This is the first sentence. And she will "
        let anchor = String(stem.suffix(32))
        w.edited(field: 1, fix: recorded("definately", "definitely", anchor: anchor))
        _ = w.update(field: 1, before: stem + "def")
        #expect(w.update(field: 1, before: "This is the first sentence. And").isEmpty)
        #expect(!w.isEmpty)
        _ = w.update(field: 1, before: stem)
        #expect(w.update(field: 1, before: stem + "definately now").map(\.original) == ["definately"])
    }

    @Test func anotherFieldEndsTheWatches() {
        var w = FixRetypeWatch<Int>()
        w.edited(field: 1, fix: recorded("teh", "the", anchor: "I like "))
        #expect(w.update(field: 2, before: "I like teh ").isEmpty)
        #expect(w.isEmpty)
    }

    @Test func cancelEndsAMatchingWatch() {
        var w = FixRetypeWatch<Int>()
        w.edited(field: 1, fix: recorded("teh", "the", anchor: "I like "))
        w.cancel(original: "teh", replacement: "the")
        #expect(w.isEmpty)
    }

    @Test func aTakenFixIsMarkedNotAutomatic() {
        var w = FixRetypeWatch<Int>()
        w.edited(field: 1, fix: recorded("teh", "the", anchor: "I like ", automatic: false))
        _ = w.update(field: 1, before: "I like ")
        #expect(w.update(field: 1, before: "I like teh ").first?.automatic == false)
    }
}

/// `FixHistory` and `FixRetypeWatch` together, as `AutocorrectFollowUp` feeds them: the hand-test cases.
struct FixRetypeWithHistoryTests {
    private struct Field {
        var history = FixHistory<Int>()
        var watch = FixRetypeWatch<Int>()

        mutating func read(_ before: String, _ after: String = "") -> [String] {
            history.update(field: 1, before: before, after: after)
            for fix in history.takeEditedAway() { watch.edited(field: 1, fix: fix) }
            return watch.update(field: 1, before: before, after: after).map(\.original)
        }
    }

    @Test func earlierWordInTheLine() {
        // "she will definately come but the food was wierd and cold": both fixed, then the caret goes
        // back after "definitely", deletes it, and types "definately" again.
        var f = Field()
        let line = "she will definately come but the food was wierd and cold"
        f.history.record(field: 1, beforeFix: "she will definately ", original: "definately", replacement: "definitely",
                         tail: " ", automatic: true)
        _ = f.read("she will definitely come but the food was wierd ")
        f.history.record(field: 1, beforeFix: "she will definitely come but the food was wierd ", original: "wierd",
                         replacement: "weird", tail: " ", automatic: true)
        let fixed = "she will definitely come but the food was weird and cold"
        _ = f.read(fixed)
        _ = line
        #expect(f.history.entries.count == 2)
        // Caret back after "definitely": parked, both still marked.
        _ = f.read("she will definitely", " come but the food was weird and cold")
        #expect(f.history.caretBack(before: "she will definitely", after: " come but the food was weird and cold") != nil)
        #expect(f.history.entries.count == 2)
        // Backspace into it: that one leaves the list, "weird" keeps its underline.
        #expect(f.read("she will definitel", " come but the food was weird and cold").isEmpty)
        #expect(f.history.entries.map(\.original) == ["wierd"])
        #expect(f.read("she will ", " come but the food was weird and cold").isEmpty)
        // Typed back as it was: rejected (text follows it).
        #expect(f.read("she will definately", " come but the food was weird and cold") == ["definately"])
        // Back at the end, "weird" is still there to undo or mark.
        let now = "she will definately come but the food was weird and cold"
        _ = f.read(now)
        let weird = f.history.newest(field: 1, before: now)
        #expect(weird?.original == "wierd")
        #expect(weird?.span == "weird and cold")
        #expect(weird.flatMap { FixHistory<Int>.revertPlan($0, before: now) }?.fixedBefore(now)
                == "she will definately come but the food was wierd and cold")
    }

    @Test func fixLongTypedPast() {
        var f = Field()
        f.history.record(field: 1, beforeFix: "keep them seperate ", original: "seperate", replacement: "separate",
                         tail: " ", automatic: true)
        _ = f.read("keep them separate ")
        f.history.record(field: 1, beforeFix: "keep them separate from us tommorow ", original: "tommorow",
                         replacement: "tomorrow", tail: " ", automatic: true)
        _ = f.read("keep them separate from us tomorrow ")
        _ = f.read("keep them separate from us tomorrow and")
        // Backspace 12 times: "tomorrow and" goes, "separate" stays.
        for n in 1...12 { _ = f.read(String("keep them separate from us tomorrow and".dropLast(n))) }
        #expect(f.history.entries.map(\.original) == ["seperate"])
        _ = f.read("keep them separate from us tommorow")
        #expect(f.read("keep them separate from us tommorow ") == ["tommorow"])
    }

    @Test func rereadFixDeletedWithTheNextWord() {
        var f = Field()
        _ = f.read("you will recieve it")
        f.history.record(field: 1, beforeFix: "you will recieve it", original: "recieve", replacement: "receive",
                         tail: " it", automatic: true)
        _ = f.read("you will receive it")
        for n in 1...10 { _ = f.read(String("you will receive it".dropLast(n))) }
        _ = f.read("you will recieve")
        #expect(f.read("you will recieve ") == ["recieve"])
    }

    @Test func typingOnPastAFixIsNoRejection() {
        var f = Field()
        f.history.record(field: 1, beforeFix: "I like teh ", original: "teh", replacement: "the", tail: " ",
                         automatic: true)
        _ = f.read("I like the ")
        #expect(f.read("I like the cat and the dog") == [])
        #expect(f.watch.isEmpty)
        #expect(f.history.entries.count == 1)
    }

    @Test func ownRewriteOfAFixIsNoRejection() {
        // Hunch changes its own fix back (a reread): `rewriteEnd`, not the user's edit.
        var f = Field()
        f.history.record(field: 1, beforeFix: "ok ngl ", original: "ngl", replacement: "nil", tail: " ",
                         automatic: true)
        _ = f.read("ok nil ")
        f.history.rewriteEnd(from: "nil ", to: "ngl ")
        #expect(f.read("ok ngl ") == [])
        #expect(f.history.takeEditedAway().isEmpty)
        #expect(f.watch.isEmpty)
    }
}
