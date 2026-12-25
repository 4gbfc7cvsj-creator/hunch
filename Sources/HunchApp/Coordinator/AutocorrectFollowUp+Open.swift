import CoreGraphics
import Foundation
import HunchCore
import HunchFocus
import HunchOverlay
import HunchText

/// Words found wrong and left as typed: the dotted line, its guesses, and putting one in
/// (`docs/features/autocorrect-underline.md`).
extension AutocorrectFollowUp {
    // MARK: Noting words

    /// The next step for the words not looked at yet (`UnsettledSpan`). Fixes that don't go in by themselves
    /// ("Underline it", words in quotes with Fix quotes off) get their line here and the look goes on.
    func nextStep(_ context: TextContext, policy: AppPolicy, checkWords: Bool, settledThrough: Int?,
                  finding: (String) -> CorrectionFinding?,
                  alternatives: (_ typed: String, _ head: String, _ current: String) -> [String]) -> UnsettledSpan<FieldID>.Step? {
        let field = context.field, applies = fixesAutomatically(policy)
        for _ in 0..<Self.maxLooks {
            let next = span.read(field: field, before: context.before, checkWords: checkWords,
                                 settledThrough: settledThrough) { stem in
                UndoneFix.sparing(finding(stem), kept: keptAsTyped(field: field))
            }
            guard case .fix(let fix)? = next, !applies || fix.quoted else { return next }
            guard marksOpenWords(policy) else { continue }
            let head = String(context.before.dropLast(fix.word.count + fix.tail.count))
            let others = alternatives(fix.word, head, fix.replacement)
            note([OpenFix(word: fix.word, guesses: [fix.replacement] + FixHistory<FieldID>.near(others, to: fix.word), tail: fix.tail)], field: field,
                 before: context.before)
        }
        return nil
    }

    /// Most words settled in one read.
    private static let maxLooks = 24

    /// Gives `found`, in the text `before` the caret, their dotted lines. How many got one.
    @discardableResult
    func note(_ found: [OpenFix], field: FieldID, before: String) -> Int {
        var noted = 0
        let kept = keptAsTyped(field: field)
        for open in found {
            let guesses = open.guesses.filter { !UndoneFix.changesKept(original: open.word, replacement: $0, kept: kept) }
            var open = open
            open.guesses = guesses
            // Hunch's own fix there has its solid line already.
            if history.trackedField == field, history.home == before,
               history.covers(back: open.word.count + open.tail.count, length: open.word.count) { continue }
            if openWords.mark(field: field, before: before, open) != nil { noted += 1 }
        }
        if noted > 0 {
            Self.log("underlined \(noted), \(openWords.entries.count) in the field")
            marks.refresh(field: field)
        }
        return noted
    }

    /// Changes a Strong reread of `original` found, as dotted lines: those whose text is still there.
    @discardableResult
    func noteReread(_ edits: [RewriteEdit], original: String, field: FieldID) -> Int {
        let now = openWords.trackedField == field ? openWords.home ?? original : original
        let units = Array(now.utf16)
        let found = FieldRewrite.stillApplicable(edits, original: original, fresh: now).compactMap { edit -> OpenFix? in
            guard let e = edit.recordable(in: now) else { return nil }
            return OpenFix(word: e.original, guesses: [e.replacement],
                           tail: String(decoding: units[e.range.upperBound...], as: UTF16.self))
        }
        return note(found, field: field, before: now)
    }

    /// One change of a reread went in: the words left as typed follow it.
    func noteOpenWords(follow step: PassPlan.Step, field: FieldID) {
        switch step.entry {
        case .record(let beforeFix, let original, let replacement, let tail, _)?:
            openWords.edited(field: field, before: beforeFix, from: original + tail, to: replacement + tail)
        case .takeBack(let from, let to)?:
            if let home = openWords.home { openWords.edited(field: field, before: home, from: from, to: to) }
        case nil:
            break
        }
    }

    // MARK: Picking

    /// ✕: the word stays as typed and isn't underlined again in this field.
    func leaveAsTyped(id: Int) {
        guard let open = openWords.entry(id: id), let field = openWords.trackedField else { return }
        for guess in open.guesses {
            for c in UndoneFix.changedWords(original: open.original, replacement: guess) {
                restoredWords.insert(field: field, word: c.word)
            }
        }
        openWords.remove(id: id)
        Self.log("underlined word left as typed")
        marks.refresh(field: field)
    }

    /// A guess was picked for word `id` (keys are held since): it goes in, and the line turns solid.
    func pickOpen(id: Int, word: String, field: FieldID?, app: AppIdentity?, policy: AppPolicy?) {
        guard let field, let app, let policy else {
            Self.log("pick: no field")
            hooks.releaseHeldKeys()
            return
        }
        busy = true
        marks.clear()
        Task { @MainActor in
            defer { finish(field: field) }
            guard let fresh = await hooks.readNow(field), fresh.field == field, fresh.selectionLength == 0,
                  !fresh.hasMarkedText else {
                Self.log("pick: no usable read")
                return
            }
            // The click moved the caret, or something changed since the bubble opened.
            openWords.update(field: field, before: fresh.before, after: fresh.after)
            guard let open = openWords.entry(id: id), let home = openWords.home, home.hasSuffix(open.span) else {
                Self.log("pick: the word is gone")
                return
            }
            hooks.holdKeys()
            let done: Bool
            if Self.isFar(open) {
                done = await changeInPlace(open, to: word, home: home, fresh: fresh, field: field, app: app,
                                           policy: policy, tone: .fixed)
            } else {
                done = await pickNearEnd(open, word: word, home: home, fresh: fresh, field: field, app: app, policy: policy)
            }
            guard done else {
                Self.log("pick: not applied")
                return
            }
            undo.reset()
            disarmUndo()
            openWords.remove(id: id)
            history.record(field: field, beforeFix: home, original: open.original, replacement: word, tail: String(open.tail),
                           automatic: false)
            let to = word + open.tail
            editApplied(field: field, after: String(home.dropLast(open.span.count)) + to, from: open.span, to: to,
                        historyDone: true)
            changed(open, to: word)
            onFixMoment?(1, field)
            endCommandZ("menu pick")
            Self.log("pick: applied (\(open.tail.count) after it\(Self.isFar(open) ? ", in place" : ""))")
        }
    }

    /// Close to the end of the text: back to the end, then the end is retyped from the word on, the way
    /// automatic fixes go in.
    private func pickNearEnd(_ open: RecordedFix, word: String, home: String, fresh: TextContext, field: FieldID,
                             app: AppIdentity, policy: AppPolicy) async -> Bool {
        var fresh = fresh
        if CaretMove.text(home: home, before: fresh.before, after: fresh.after)?.isEmpty == false {
            guard let moved = await caretBackToEnd(field: field, home: home, fix: open, from: fresh, app: app) else {
                return false
            }
            fresh = moved
        }
        guard case .success(let plan) = FixHistory<FieldID>.revertStep(open, before: fresh.before, to: word) else {
            Self.log("pick: text around the word changed")
            return false
        }
        hooks.holdKeys()
        return await retypeBehindCaret(plan, fresh: fresh, field: field, app: app, policy: policy, tone: .fixed)
    }

    // MARK: Changing a word where it is

    /// Too much text after the word to retype it (or a line break in it).
    static func isFar(_ fix: RecordedFix) -> Bool {
        fix.tail.count > CatchUpPlan.maxKeyboardTail || fix.tail.contains(where: \.isNewline)
    }

    /// Changes `fix`'s word to `word` right where it is: the click on it left the caret in or next to it, so
    /// a few arrow keys reach its end in any app. Then the caret goes back to where the user was typing
    /// when the app allows it or it is near enough; else it stays after the word. True once the word is
    /// seen changed.
    func changeInPlace(_ fix: RecordedFix, to word: String, home: String, fresh: TextContext, field: FieldID,
                       app: AppIdentity, policy: AppPolicy, tone: FixPulse.Tone) async -> Bool {
        let upToWord = String(home.dropLast(fix.tail.count))
        guard let there = await caretToWordEnd(fix, home: home, upToWord: upToWord, fresh: fresh, field: field, app: app),
              there.before.hasSuffix(fix.replacement) else { return false }
        hooks.holdKeys()
        guard stillHolding("pick") else { return false }
        let expected = String(there.before.dropLast(fix.replacement.count)) + word
        guard let shown = await replaceTail(original: there.before, deleting: fix.replacement.count, typing: word,
                                            expecting: expected, field: field, app: app, policy: policy,
                                            what: "pick") else { return false }
        await highlight(field: field, back: word.utf16.count, length: word.utf16.count, tone: tone, when: shown)
        await caretToEnd(tail: String(fix.tail), after: word, field: field, app: app)
        return true
    }

    /// The caret at the end of the word: through Accessibility, else with arrow keys. The read there.
    private func caretToWordEnd(_ fix: RecordedFix, home: String, upToWord: String, fresh: TextContext, field: FieldID,
                                app: AppIdentity) async -> TextContext? {
        func steps(_ read: TextContext) -> Int? {
            FixHistory<FieldID>.stepsToWordEnd(fix, home: home, before: read.before, after: read.after)
        }
        guard let first = steps(fresh) else {
            Self.log("pick: the field changed")
            return nil
        }
        if first == 0 { return fresh }
        let atWord: (TextContext) -> Bool = {
            $0.selectionLength == 0 && CatchUpPlan.unchanged(before: $0.before, originalBefore: upToWord)
        }
        // The UTF-16 length of the text between the caret and the word's end.
        let between = first > 0 ? upToWord.suffix(first).utf16.count : -fix.tail.prefix(-first).utf16.count
        // Also after a "no": Chromium moves the caret late, and arrow keys on top would go past the word.
        _ = await hooks.moveCaretForward(field, between, fix.anchor + fix.replacement)
        if await awaitRead(field, until: atWord) != nil { return await resting(field, at: atWord) }
        guard let now = await hooks.readNow(field), now.field == field, now.selectionLength == 0, let left = steps(now) else {
            Self.log("pick: the caret can't be placed (no read)")
            return nil
        }
        if left == 0 { return now }
        guard abs(left) <= Self.maxCaretWalk else {
            Self.log("pick: the caret is too far from the word")
            return nil
        }
        for _ in 0..<abs(left) where !hooks.pressKey(left > 0 ? Self.rightArrow : Self.leftArrow, false, app) {
            Self.log("pick: arrow key refused")
            return nil
        }
        guard await awaitRead(field, until: atWord) != nil else {
            Self.log("pick: the caret didn't reach the word")
            return nil
        }
        return await resting(field, at: atWord)
    }

    /// The read once the caret has stayed where `there` wants it for a moment: a move still on its way
    /// must not shift it while the word is replaced.
    private func resting(_ field: FieldID, at there: (TextContext) -> Bool) async -> TextContext? {
        var last: TextContext?
        for _ in 0..<3 {
            try? await Task.sleep(for: Self.caretRest)
            guard let read = await hooks.readNow(field), read.field == field, there(read) else {
                Self.log("pick: the caret moved on")
                return nil
            }
            last = read
        }
        return last
    }

    private static let caretRest: Duration = .milliseconds(40)

    /// From the end of the changed word back over `tail` to where the user was typing, where possible.
    private func caretToEnd(tail: String, after word: String, field: FieldID, app: AppIdentity) async {
        let expected = String((word + tail).suffix(120))
        if await hooks.moveCaretForward(field, tail.utf16.count, expected) { return }
        // It may still land (see `caretToWordEnd`).
        if await awaitRead(field, until: { $0.selectionLength == 0 && $0.before.hasSuffix(expected) }) != nil { return }
        guard tail.count <= Self.maxCaretWalk, let now = await hooks.readNow(field), now.field == field,
              now.selectionLength == 0, now.before.hasSuffix(word) else {
            Self.log("pick: the caret stays after the word")
            return
        }
        for _ in 0..<tail.count where !hooks.pressKey(Self.rightArrow, false, app) { return }
        _ = await awaitRead(field) { CatchUpPlan.unchanged(before: $0.before, originalBefore: String((word + tail).suffix(60))) }
    }
}
