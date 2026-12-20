import Testing
@testable import HunchText

// Command+Z reaches Hunch's newest fix after a few typed characters, by position and never by time
// (the TextEdit hand test, 2026-12-12, finding U-B): late fixes nearly always have a key after them.

private struct Typing {
    var history = FixHistory<Int>()
    var window: CommandZWindow
    var before: String

    /// A fix of the end of `beforeFix` (`original + tail` → `replacement + tail`), as Hunch makes it.
    init(_ beforeFix: String, original: String, replacement: String, tail: String = "") {
        history.update(field: 1, before: beforeFix)
        history.record(field: 1, beforeFix: beforeFix, original: original, replacement: replacement, tail: tail,
                       automatic: true)
        before = String(beforeFix.dropLast(original.count + tail.count)) + replacement + tail
        history.update(field: 1, before: before)
        window = CommandZWindow(home: before)
    }

    /// Types `text` a character at a time, each key reported and then read.
    mutating func type(_ text: String) {
        for c in text {
            window.key(isCharacter: c != "\n")
            before.append(c)
            read()
        }
    }

    mutating func read(selection: Int = 0) {
        history.update(field: 1, before: before)
        window.read(before: before, selectionLength: selection)
    }

    var target: CommandZWindow.Target { window.target(newest: history.entries.last, before: before) }

    var targetFix: RecordedFix? {
        if case .fix(let f) = target { return f }
        return nil
    }
}

struct CommandZWindowTests {
    @Test func secondCommandZAfterTypingOnStepsBackToTheOlderFix() {
        // Two fixes; "w" typed after the newest. The first Command+Z takes back the newest in reach.
        var t = Typing("teh ", original: "teh", replacement: "the", tail: " ")
        t.before = "the cat sat on teh "
        t.history.update(field: 1, before: t.before)
        t.history.record(field: 1, beforeFix: t.before, original: "teh", replacement: "the",
                         tail: " ", automatic: true)
        t.before = "the cat sat on the "
        t.history.update(field: 1, before: t.before)
        t.window = CommandZWindow(home: t.before)
        t.type("w")
        guard let newest = t.targetFix,
              let plan = FixHistory<Int>.revertPlan(newest, before: t.before) else {
            Issue.record("expected the newest fix in reach"); return
        }
        #expect(newest.span == "the w")
        // The revert went in: the window is not ended (a Command+Z, not a menu pick)...
        #expect(!CommandZWindow.endsAfterRevert(pickedID: nil, commandZ: t.window))
        #expect(CommandZWindow.endsAfterRevert(pickedID: newest.id, commandZ: nil))
        let after = plan.fixedBefore(t.before)
        #expect(after == "the cat sat on teh w")
        t.history.remove(id: newest.id)
        t.history.rewriteEnd(from: plan.span, to: plan.replacement + plan.tail)
        t.before = after
        t.history.update(field: 1, before: after)
        // ...and Hunch's change reopened it: the second Command+Z is Hunch's, for the older fix.
        t.window = CommandZWindow(home: after)
        #expect(t.target == .newestMatching)
        #expect(t.history.matching(field: 1, before: after).first?.original == "teh")
    }

    @Test func untouchedIsTheOldWindow() {
        let t = Typing("we left becuase mnoday ", original: "mnoday", replacement: "monday", tail: " ")
        #expect(t.target == .newestMatching)
        #expect(t.window.isOpen)
    }

    @Test func spanFixWithALetterTypedAfter() {
        // "becuase mnoday" → "because monday" lands after the space; "w" comes after it.
        var t = Typing("we left becuase mnoday ", original: "becuase mnoday", replacement: "because monday",
                       tail: " ")
        t.type("w")
        let fix = t.targetFix
        #expect(fix?.original == "becuase mnoday")
        #expect(fix?.tail == " w")
        // Putting it back types " w" again after it.
        let plan = fix.flatMap { FixHistory<Int>.revertPlan($0, before: t.before) }
        #expect(plan?.fixedBefore(t.before) == "we left becuase mnoday w")
    }

    @Test func aShortWordTypedAfterStaysInReach() {
        var t = Typing("I ate the nata ", original: "nata", replacement: "nada", tail: " ")
        t.type("jelly")
        #expect(t.targetFix?.tail == " jelly")
        t.type(" ")
        #expect(t.targetFix?.tail == " jelly ")  // 7: still in reach
    }

    @Test func aSecondWordPutsItOutOfReach() {
        var t = Typing("I ate the nata ", original: "nata", replacement: "nada", tail: " ")
        t.type("jelly to")
        #expect(t.targetFix == nil)
        guard case .none(let why) = t.target else { Issue.record("expected none"); return }
        #expect(why.contains("out of reach"))
        // The window itself stays open (a later undo of Hunch's would start a new one); only the
        // target is gone, so the coordinator disarms Command+Z.
        #expect(t.window.isOpen)
    }

    @Test func limitIsExact() {
        var t = Typing("teh ", original: "teh", replacement: "the", tail: " ")
        t.type("1234567")  // tail " 1234567": 8
        #expect(t.targetFix != nil)
        t.type("8")
        #expect(t.targetFix == nil)
    }

    @Test func aReturnClosesIt() {
        var t = Typing("teh ", original: "teh", replacement: "the", tail: " ")
        t.window.key(isCharacter: false)  // Return reported as a key
        #expect(t.window.closed == .otherKey)
        #expect(t.target == .none("a key"))
    }

    @Test func aNewlineSeenInAReadClosesIt() {
        // A Return the coordinator didn't hear as a key (a pasted line break): the read closes it.
        var t = Typing("teh ", original: "teh", replacement: "the", tail: " ")
        t.window.key(isCharacter: true)
        t.before += "a\n"
        t.read()
        #expect(t.window.closed == .newline)
        #expect(t.targetFix == nil)
    }

    @Test func aBackspaceClosesIt() {
        var t = Typing("teh ", original: "teh", replacement: "the", tail: " ")
        t.type("ab")
        t.window.key(isCharacter: false)  // Backspace
        t.before.removeLast()
        t.read()
        #expect(t.window.closed == .otherKey)
        // Typing again doesn't reopen it.
        t.type("b")
        #expect(t.targetFix == nil)
    }

    @Test func aDeletionSeenOnlyInAReadClosesIt() {
        // Cut from a menu: no key reported, the text shrank.
        var t = Typing("teh ", original: "teh", replacement: "the", tail: " ")
        t.type("abc")
        t.before.removeLast(2)
        t.read()
        #expect(t.window.closed == .textChanged)
        #expect(t.targetFix == nil)
    }

    @Test func aSelectionClosesIt() {
        var t = Typing("teh ", original: "teh", replacement: "the", tail: " ")
        t.type("a")
        t.read(selection: 3)
        #expect(t.window.closed == .moved)
    }

    @Test func onlyTheNewestFix() {
        // Two fixes; typed on after the newer one: Command+Z reaches only that one.
        var t = Typing("teh ", original: "teh", replacement: "the", tail: " ")
        t.type("cta ")
        t.history.record(field: 1, beforeFix: t.before, original: "cta", replacement: "cat", tail: " ", automatic: true)
        t.before = "the cat "
        t.history.update(field: 1, before: t.before)
        t.window = CommandZWindow(home: t.before)
        t.type("s")
        #expect(t.targetFix?.original == "cta")
        // Typed on past reach of the newest: the older one, further back, isn't reached either.
        t.type("it on it")  // " sit on it": 10
        #expect(t.targetFix == nil)
    }

    @Test func aKeyBeforeTheReadCountsAsTypedOn() {
        // Command+Z right after a letter, before any read shows it: the undo's fresh read decides.
        var t = Typing("teh ", original: "teh", replacement: "the", tail: " ")
        t.window.key(isCharacter: true)
        #expect(t.window.typedOn)
        t.before += "q"
        t.read()
        #expect(t.targetFix?.tail == " q")
    }

    @Test func aReadThatShowsTypingWithoutAKeyCountsToo() {
        var t = Typing("teh ", original: "teh", replacement: "the", tail: " ")
        t.before += "qu"
        t.read()
        #expect(t.window.typedOn)
        #expect(t.targetFix?.tail == " qu")
    }

    @Test func untouchedReadsKeepTheOldWindow() {
        var t = Typing("teh ", original: "teh", replacement: "the", tail: " ")
        t.read()
        t.read()
        #expect(t.target == .newestMatching)
    }

    @Test func untouchedButChangedClosesIt() {
        var t = Typing("hello teh ", original: "teh", replacement: "the", tail: " ")
        t.before = "hello th"
        t.read()
        #expect(t.window.closed == .textChanged)
    }

    @Test func rereadFixWithLettersAfterIt() {
        // A Strong reread changes a word just behind the caret while "an" is being typed.
        var t = Typing("I recieved it an", original: "recieved", replacement: "received", tail: " it an")
        // Its tail " it an" is 6: in reach right away.
        #expect(t.target == .newestMatching)
        t.type("d")
        #expect(t.targetFix?.original == "recieved")
        #expect(t.targetFix?.tail == " it and")
    }

    @Test func rereadFixFarBackIsOutOfReachOnceTypedOn() {
        var t = Typing("I recieved it yesterday", original: "recieved", replacement: "received",
                       tail: " it yesterday")
        #expect(t.target == .newestMatching)  // untouched: the old window still reaches it
        t.type(" ")
        #expect(t.targetFix == nil)
    }

    @Test func closedStaysClosed() {
        var t = Typing("teh ", original: "teh", replacement: "the", tail: " ")
        t.window.close(.moved)
        t.window.key(isCharacter: true)
        t.read()
        #expect(t.window.closed == .moved)
    }
}
