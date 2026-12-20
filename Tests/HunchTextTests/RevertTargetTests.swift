import Testing
@testable import HunchText

/// Which fix a revert puts back: Command+Z's window against the undo's read, the fix found in the
/// field, and the plan (`CommandZWindow.target(reading:…)`, `FixHistory.revertCandidate`, `revertStep`).
struct RevertTargetTests {
    /// A field with `fixes` made in order, each fixing the end of the text typed so far, then `then` typed.
    private struct Field {
        var history = FixHistory<Int>()
        var before = ""

        mutating func type(_ text: String) {
            before += text
            history.update(field: 1, before: before)
        }

        @discardableResult
        mutating func fix(_ original: String, _ replacement: String, tail: String = " ") -> Int {
            type(original + tail)
            let id = history.record(field: 1, beforeFix: before, original: original, replacement: replacement,
                                    tail: tail, automatic: true)!
            before = String(before.dropLast(original.count + tail.count)) + replacement + tail
            history.update(field: 1, before: before)
            return id
        }
    }

    // MARK: Command+Z's window

    @Test func untouchedWindowStepsBackThroughTheNewestMatching() {
        var f = Field()
        f.fix("teh", "the")
        let window = CommandZWindow(home: f.before)
        #expect(window.target(reading: f.before, after: "", selectionLength: 0, history: &f.history, field: 1)
            == .newestMatching)
    }

    @Test func typedOnTheHistoryFollowsTheReadFirst() {
        var f = Field()
        f.fix("teh", "the")
        let window = CommandZWindow(home: f.before)
        // Two keys typed after the fix, not read by the history yet.
        let read = f.before + "ca"
        let target = window.target(reading: read, after: "", selectionLength: 0, history: &f.history, field: 1)
        guard case .fix(let fix) = target else {
            Issue.record("expected the newest fix in reach, got \(target)")
            return
        }
        #expect(fix.replacement == "the")
        #expect(fix.tail == " ca")
        #expect(f.history.home == read)
    }

    @Test func aSelectionEndsTheWindow() {
        var f = Field()
        f.fix("teh", "the")
        let window = CommandZWindow(home: f.before)
        guard case .none = window.target(reading: f.before, after: "", selectionLength: 3, history: &f.history, field: 1)
        else {
            Issue.record("a selection should hand Command+Z to the app")
            return
        }
    }

    // MARK: The fix found in the field

    @Test func newestFixByDefault() throws {
        var f = Field()
        f.fix("teh", "the")
        let newer = f.fix("adn", "and")
        let c = try f.history.revertCandidate(field: 1, id: nil, before: f.before, after: "", menuSnapshot: nil).get()
        #expect(c.fix.id == newer)
        #expect(c.home == f.before)
        #expect(c.caretBack == 0)
    }

    @Test func theFixAskedFor() throws {
        var f = Field()
        let older = f.fix("teh", "the")
        f.fix("adn", "and")
        let c = try f.history.revertCandidate(field: 1, id: older, before: f.before, after: "", menuSnapshot: nil).get()
        #expect(c.fix.id == older)
    }

    @Test func caretMovedBackOverUnchangedText() throws {
        var f = Field()
        f.fix("teh", "the")
        let home = f.before  // "the "
        let c = try f.history.revertCandidate(field: 1, id: nil, before: "th", after: "e ", menuSnapshot: nil).get()
        #expect(c.home == home)
        #expect(c.caretBack == 2)
    }

    @Test func aChangedFieldOrAnUnknownFixDoesNothing() {
        var f = Field()
        f.fix("teh", "the")
        #expect(f.history.revertCandidate(field: 1, id: nil, before: "xyz", after: "", menuSnapshot: nil)
            == .failure(.fieldChanged))
        #expect(f.history.revertCandidate(field: 1, id: 999, before: f.before, after: "", menuSnapshot: nil)
            == .failure(.nothingMatches))
        #expect(FixHistory<Int>().revertCandidate(field: 1, id: nil, before: "", after: "", menuSnapshot: nil)
            == .failure(.fieldChanged))
    }

    @Test func anOpenMenusFixIsFoundWhereItWas() throws {
        var f = Field()
        let id = f.fix("teh", "the")
        let fix = try #require(f.history.entry(id: id))
        let home = f.before
        // The host reported a change while the menu had the keyboard: the history lost the fix.
        f.history.update(field: 1, before: "something else")
        #expect(f.history.revertCandidate(field: 1, id: id, before: home, after: "", menuSnapshot: nil)
            == .failure(.fieldChanged))
        let c = try f.history.revertCandidate(field: 1, id: id, before: home, after: "",
                                              menuSnapshot: (fix: fix, home: home)).get()
        #expect(c.fix == fix)
        #expect(c.home == home)
        // Only the fix the menu is open for.
        #expect(f.history.revertCandidate(field: 1, id: nil, before: home, after: "",
                                          menuSnapshot: (fix: fix, home: home)) == .failure(.fieldChanged))
    }

    // MARK: The plan

    @Test func putsBackTheWordAsTyped() throws {
        var f = Field()
        let id = f.fix("teh", "the")
        let fix = try #require(f.history.entry(id: id))
        let plan = try FixHistory<Int>.revertStep(fix, before: f.before, to: nil).get()
        #expect(plan == CatchUpPlan(word: "the", replacement: "teh", tail: " "))
    }

    @Test func putsInAnotherPickedWord() throws {
        var f = Field()
        let id = f.fix("teh", "the")
        let fix = try #require(f.history.entry(id: id))
        let plan = try FixHistory<Int>.revertStep(fix, before: f.before, to: "tech").get()
        #expect(plan.replacement == "tech")
    }

    @Test func pickingTheFixItselfOrAChangedTextDoesNothing() throws {
        var f = Field()
        let id = f.fix("teh", "the")
        let fix = try #require(f.history.entry(id: id))
        #expect(FixHistory<Int>.revertStep(fix, before: f.before, to: "the") == .failure(.fixItselfPicked))
        #expect(FixHistory<Int>.revertStep(fix, before: "then ", to: nil) == .failure(.textAroundChanged))
    }
}
