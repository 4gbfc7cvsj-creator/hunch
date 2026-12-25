import Foundation
import Testing
@testable import HunchText

/// A Strong reread's changes going into the field: the stretch retyped, each change recorded for
/// its underline, Backspace right after, and putting the pass back.
struct PassPlanTests {
    /// An edit of the first `original` in `text` (at or after `from`, in UTF-16 units).
    private func edit(_ original: String, _ replacement: String, in text: String, from: Int = 0,
                      typed: String? = nil, replaces: [Int] = [], reverts: Bool = false) -> OwnFixEdit {
        let ns = text as NSString
        let r = ns.range(of: original, range: NSRange(location: from, length: ns.length - from))
        return OwnFixEdit(edit: RewriteEdit(range: r.location..<(r.location + r.length), original: original,
                                            replacement: replacement, kind: .word),
                          typed: typed, replacesFixes: replaces, revertsFix: reverts)
    }

    private func plan(_ edits: [OwnFixEdit], original: String, fresh: String? = nil) -> Result<PassPlan, PassPlan.Skip> {
        PassPlan.make(edits, original: original, fresh: fresh ?? original)
    }

    // MARK: make

    @Test func splitsAtTheFirstChange() throws {
        let text = "i realy thnk so "
        let p = try plan([edit("realy", "really", in: text), edit("thnk", "think", in: text)], original: text).get()
        #expect(p.head == "i ")
        #expect(p.old == "realy thnk so ")
        #expect(p.new == "really think so ")
        #expect(p.after == "i really think so ")
        #expect(p.changes.count == 2)
    }

    @Test func typedOnSinceThePassKeepsTheChanges() throws {
        let text = "i realy think "
        let p = try plan([edit("realy", "really", in: text)], original: text, fresh: text + "so").get()
        #expect(p.old == "realy think so")
        #expect(p.after == "i really think so")
    }

    @Test func dropsChangesTheFieldNoLongerHolds() throws {
        let text = "i realy thnk so "
        let fresh = "i realy thank so "
        let p = try plan([edit("realy", "really", in: text), edit("thnk", "think", in: text)], original: text,
                         fresh: fresh).get()
        #expect(p.changes.map(\.edit.original) == ["realy"])
        #expect(p.after == "i really thank so ")
    }

    @Test func nothingWhenEveryChangeIsGone() {
        let text = "i realy think so "
        #expect(plan([edit("realy", "really", in: text)], original: text, fresh: "i really think so ")
            == .failure(.fieldChanged))
        #expect(plan([], original: text) == .failure(.fieldChanged))
    }

    // MARK: changedSpans

    /// The text a span points at in `after`.
    private func word(_ span: PassPlan.Span, in after: String) -> String {
        let units = Array(after.utf16)
        let start = units.count - span.back
        return String(decoding: units[start..<(start + span.length)], as: UTF16.self)
    }

    @Test func spansCoverOnlyTheChangedWords() throws {
        let text = "i realy like it and thnk so "
        let p = try plan([edit("realy", "really", in: text), edit("thnk", "think", in: text)], original: text).get()
        #expect(p.changedSpans.map { word($0, in: p.after) } == ["really", "think"])
        #expect(p.changedSpans.first == PassPlan.Span(back: p.after.utf16.count - 2, length: 6))
    }

    @Test func spansFollowTextTypedSinceThePass() throws {
        let text = "i realy think "
        let p = try plan([edit("realy", "really", in: text)], original: text, fresh: text + "so").get()
        #expect(p.changedSpans.map { word($0, in: p.after) } == ["really"])
    }

    @Test func spansLeaveOutSpacesAndDroppedWords() throws {
        let text = "the the cat sat onthe mat "
        let p = try plan([edit("the ", "", in: text), edit("onthe", "on the", in: text)], original: text).get()
        #expect(p.after == "the cat sat on the mat ")
        #expect(p.changedSpans.map { word($0, in: p.after) } == ["on the"])
    }

    @Test func spansCountUTF16() throws {
        let text = "hi 👋 teh end "
        let p = try plan([edit("teh", "the", in: text)], original: text).get()
        #expect(p.changedSpans.map { word($0, in: p.after) } == ["the"])
    }

    @Test func stretchLongerThanTheLimitIsNotRetyped() {
        let text = "teh " + String(repeating: "a ", count: 200)
        #expect(text.count > PassPlan.maxStretch)
        #expect(plan([edit("teh", "the", in: text)], original: text) == .failure(.stretchTooLong))
        let short = "teh " + String(repeating: "a ", count: 198)
        #expect(short.count == PassPlan.maxStretch)
        #expect((try? plan([edit("teh", "the", in: short)], original: short).get()) != nil)
    }

    @Test func lineBreakTypedSinceDropsThePass() {
        let text = "teh cat"
        #expect(plan([edit("teh", "the", in: text)], original: text, fresh: "teh cat\nnext") == .failure(.lineBreak))
    }

    @Test func changesThatCancelOutDoNothing() {
        let text = "teh cat "
        #expect(plan([edit("teh", "teh", in: text)], original: text) == .failure(.noChange))
    }

    // MARK: steps

    @Test func recordsEachChangeOnTheTextBeforeIt() throws {
        let text = "i realy thnk so "
        let p = try plan([edit("realy", "really", in: text), edit("thnk", "think", in: text)], original: text).get()
        #expect(p.steps == [
            .init(removes: [], entry: .record(beforeFix: "i realy thnk so ", original: "realy", replacement: "really",
                                              tail: " thnk so ", typed: nil)),
            .init(removes: [], entry: .record(beforeFix: "i really thnk so ", original: "thnk", replacement: "think",
                                              tail: " so ", typed: nil)),
        ])
    }

    @Test func laterChangesShiftByEarlierOnesInUTF16() throws {
        let text = "😀 realy adn so "
        let p = try plan([edit("realy", "really", in: text), edit("adn", "and", in: text)], original: text).get()
        #expect(p.after == "😀 really and so ")
        #expect(p.steps.last == .init(removes: [], entry: .record(beforeFix: "😀 really adn so ", original: "adn",
                                                                  replacement: "and", tail: " so ", typed: nil)))
    }

    @Test func changeOverAnOwnFixRemovesItAndUndoesToTheTypedWord() throws {
        let text = "it went quality well "
        let p = try plan([edit("quality", "quantity", in: text, typed: "quialty", replaces: [3])], original: text).get()
        #expect(p.steps == [.init(removes: [3], entry: .record(beforeFix: text, original: "quality",
                                                               replacement: "quantity", tail: " well ", typed: "quialty"))])
    }

    @Test func takingBackAnOwnFixHasNoUnderline() throws {
        let text = "it went quality well "
        let p = try plan([edit("quality", "quialty", in: text, replaces: [3], reverts: true)], original: text).get()
        #expect(p.steps == [.init(removes: [3], entry: .takeBack(from: "quality well ", to: "quialty well "))])
    }

    @Test func addedWordIsRecordedWithTheWordBefore() throws {
        let text = "send it me "
        let added = OwnFixEdit(edit: RewriteEdit(range: 8..<8, original: "", replacement: "to ", kind: .added))
        let p = try plan([added], original: text).get()
        #expect(p.after == "send it to me ")
        #expect(p.steps == [.init(removes: [], entry: .record(beforeFix: text, original: "it ", replacement: "it to ",
                                                              tail: "me ", typed: nil))])
    }

    @Test func droppedWordWithNoWordToJoinRecordsNothing() throws {
        let text = "the "
        let dropped = OwnFixEdit(edit: RewriteEdit(range: 0..<4, original: "the ", replacement: "", kind: .dropped))
        let p = try plan([dropped], original: text).get()
        #expect(p.after == "")
        #expect(p.steps == [.init(removes: [], entry: nil)])
        #expect(p.backspaceUndo == .unavailable)
    }

    // MARK: Backspace right after

    @Test func oneChangeAtTheCaretUndoesTheWholeStretch() throws {
        let text = "see you tomorow "
        let p = try plan([edit("tomorow", "tomorrow", in: text)], original: text).get()
        #expect(p.backspaceUndo == .whole(.init(beforeFix: text, original: "tomorow", fix: "tomorrow", trailing: " ")))
    }

    @Test func severalChangesUndoOnlyTheNearest() throws {
        let text = "i realy thnk so "
        let p = try plan([edit("realy", "really", in: text), edit("so", "soo", in: text, from: 8)], original: text).get()
        #expect(p.backspaceUndo == .nearestOnly(.init(beforeFix: "i really thnk so ", original: "really thnk so",
                                                      fix: "really thnk soo", trailing: " ")))
    }

    @Test func changeBehindTheCaretLeavesBackspaceAlone() throws {
        let text = "teh cat sat "
        let p = try plan([edit("teh", "the", in: text)], original: text).get()
        #expect(p.backspaceUndo == .notAtCaret)
    }

    @Test func stretchThatCannotBeSplitHasNoUndo() throws {
        // Nothing trails the change: a first Backspace would eat into the word.
        let text = "i realy thnk"
        let p = try plan([edit("realy", "really", in: text), edit("thnk", "think", in: text)], original: text).get()
        #expect(p.backspaceUndo == .unavailable)
    }

    // MARK: Putting a pass back

    @Test func revertTailIsWhatWasTypedAfter() {
        #expect(PassPlan.revertTail(before: "i really think so ", head: "i ", new: "really think ") == .success("so "))
        #expect(PassPlan.revertTail(before: "i really think ", head: "i ", new: "really think ") == .success(""))
    }

    @Test func revertTailNeedsThePassStillThere() {
        #expect(PassPlan.revertTail(before: "i realy think so", head: "i ", new: "really think ") == .failure(.fieldChanged))
    }

    @Test func revertTailRefusesLongOrMultilineTyping() {
        let long = String(repeating: "a", count: PassPlan.maxRevertTail + 1)
        #expect(PassPlan.revertTail(before: "i the " + long, head: "i ", new: "the ") == .failure(.tooMuchTyped))
        #expect(PassPlan.revertTail(before: "i the a\nb", head: "i ", new: "the ") == .failure(.tooMuchTyped))
        let max = String(repeating: "a", count: PassPlan.maxRevertTail)
        #expect(PassPlan.revertTail(before: "i the " + max, head: "i ", new: "the ") == .success(max))
    }

    // MARK: Helpers used with passes

    @Test func ownFixesAreTheAutomaticOnesWithTheirRanges() {
        let before = "😀 i went their way "
        let automatic = RecordedFix(id: 4, original: "thier", replacement: "their", span: "their way ", anchor: "went ",
                                    automatic: true, confidence: nil)
        let taken = RecordedFix(id: 5, original: "wnet", replacement: "went", span: "went their way ", anchor: "i ",
                                automatic: false)
        let fixes = OwnFix.automatic(in: [automatic, taken], before: before)
        #expect(fixes == [OwnFix(range: 10..<15, typed: "thier", fixed: "their", id: 4)])
    }

    @Test func caretWalkCountsCharactersBackToHome() {
        #expect(CatchUpPlan.caretWalk(home: "hello world", before: "hello", after: " world!") == 6)
        #expect(CatchUpPlan.caretWalk(home: "hello 😀", before: "hello", after: " 😀") == 2)
        #expect(CatchUpPlan.caretWalk(home: "hello", before: "hello", after: "") == 0)
    }

    @Test func caretWalkRefusesAChangedField() {
        #expect(CatchUpPlan.caretWalk(home: "hello world", before: "hello", after: " wor") == nil)
        #expect(CatchUpPlan.caretWalk(home: "hello world", before: "help", after: "o world") == nil)
    }
}
