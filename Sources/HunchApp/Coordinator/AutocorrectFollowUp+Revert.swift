import CoreGraphics
import Foundation
import HunchCore
import HunchFocus
import HunchOverlay
import HunchHistory
import HunchText

/// Undo a fix later: the revert shortcut, the menu under a fixed word, and putting a fix back.
extension AutocorrectFollowUp {
    // MARK: Undo a fix later

    /// A fix taken with Tab went in: `before` was the text before the caret then, its last
    /// `deleteCount` characters were replaced with `replacement`.
    func noteTabFix(field: FieldID, before: String, deleteCount: Int, replacement: String) {
        guard !busy, deleteCount > 0, deleteCount <= before.count else { return }
        let original = String(before.suffix(deleteCount))
        history.record(field: field, beforeFix: before, original: original, replacement: replacement, tail: "",
                       automatic: false)
        publishRevertWaiting()
        onFixMoment?(1, field)
    }

    /// The revert shortcut was consumed (the keyboard monitor is holding keys since): put back what
    /// was typed for the newest fix still in the field.
    func revertNewest(field: FieldID?, app: AppIdentity?, policy: AppPolicy?) {
        // The newest fix is from a rewrite pass: the whole pass goes back.
        if let pass = lastPass, pass.field == field, let home = history.home,
           let newest = history.newest(field: pass.field, before: home), pass.ids.contains(newest.id),
           let app, let policy {
            revertPass(pass, app: app, policy: policy)
            return
        }
        revert(id: nil, field: field, app: app, policy: policy)
    }

    /// Most characters walked with Right to bring the caret back to where the user was typing.
    static let maxCaretWalk = 300

    /// The caret was moved back over unchanged text (a click into the fixed word): put it back at
    /// `home`, through Accessibility, else with Right (Chromium refuses the caret move). The read
    /// there, or nil (logged).
    private func caretBackToEnd(field: FieldID, home: String, fix: RecordedFix, from read: TextContext,
                                app: AppIdentity) async -> TextContext? {
        let atHome: (TextContext) -> Bool = {
            $0.selectionLength == 0 && CatchUpPlan.unchanged(before: $0.before, originalBefore: home)
        }
        let utf16 = home.utf16.count - read.before.utf16.count
        let expected = String(home.suffix(fix.anchor.count + fix.span.count))
        if await hooks.moveCaretForward(field, utf16, expected), let moved = await awaitRead(field, until: atHome) {
            return moved
        }
        // Whatever the refused move left: read again, then walk the characters still between.
        guard let now = await hooks.readNow(field), now.field == field, now.selectionLength == 0 else {
            Self.log("revert: caret not back at the end (no read)")
            return nil
        }
        if atHome(now) { return now }
        guard let steps = CatchUpPlan.caretWalk(home: home, before: now.before, after: now.after) else {
            Self.log("revert: caret not back at the end (field changed)")
            return nil
        }
        guard steps <= Self.maxCaretWalk else {
            Self.log("revert: caret too far from the end for arrow keys")
            return nil
        }
        for _ in 0..<steps where !hooks.pressKey(Self.rightArrow, false, app) {
            Self.log("revert: arrow key refused")
            return nil
        }
        guard let moved = await awaitRead(field, until: atHome) else {
            Self.log("revert: caret not back at the end after arrow keys")
            return nil
        }
        return moved
    }

    /// A word was picked in the menu under a fixed word: the word as typed (revert), another
    /// candidate, or one the user typed. `settle`: the menu had the keyboard; give the host a moment
    /// to take it back first.
    func changeMarked(id: Int, to word: String, settle: Bool, field: FieldID?, app: AppIdentity?, policy: AppPolicy?) {
        guard !busy else {
            Self.log("revert: busy, menu choice dropped")
            return
        }
        hooks.holdKeys()
        revert(id: id, to: word, settle: settle, field: field, app: app, policy: policy)
    }

    /// What the menu under fix `id` offers: the word as typed, the fix, and the other words it could
    /// be (`alternatives` gets the typed word, the text before it and the fix in place).
    func choices(id: Int, alternatives: (_ typed: String, _ head: String, _ current: String) -> [String]) -> FixChoices? {
        guard let fix = history.entry(id: id), let home = history.home, home.hasSuffix(fix.span),
              let field = history.trackedField else { return nil }
        menuSnapshot = (field, fix, home)
        let head = String(home.dropLast(fix.span.count))
        let others = FixHistory<FieldID>.isSingleWord(fix.original)
            ? alternatives(fix.original, head, fix.replacement) : []
        return FixChoices(typed: fix.original, current: fix.replacement, alternatives: others)
    }


    /// Puts back fix `id` (nil: the newest still there), or puts `word` in its place. Checks the
    /// field holds exactly the fix and what was typed after it, with the text before it unchanged;
    /// the caret, moved back over unchanged text (a click into the word), goes back to the end
    /// first. Anything else: nothing.
    /// `giveBackIfUntouched`: called when the revert stops before typing anything (Command+Z goes to
    /// the app then); never once it started changing the text.
    /// `reach`: Command+Z's window (`CommandZWindow`), checked against the fresh read: typed on since
    /// Hunch's change, only the newest fix in reach goes back; out of reach, nothing (the app's undo).
    func revert(id: Int?, to word: String? = nil, settle: Bool = false, field: FieldID?, app: AppIdentity?,
                policy: AppPolicy?, reach: CommandZWindow? = nil, giveBackIfUntouched: (() -> Void)? = nil) {
        guard !busy else { return }
        guard let field, let app, let policy else {
            Self.log("revert: no field")
            giveBackIfUntouched?()
            hooks.releaseHeldKeys()
            return
        }
        busy = true
        marks.clear()
        Task { @MainActor in
            var giveBack = giveBackIfUntouched
            defer {
                giveBack?()
                finish(field: field)
            }
            // The menu had the keyboard: wait for the host to take it back (reads fail until then).
            var first: TextContext?
            if settle, !(await hooks.ensureFrontmost(app)) {
                Self.log("revert: \(app.bundleID) not frontmost after the menu")
                return
            }
            if settle {
                let deadline = ContinuousClock.now + .milliseconds(800)
                while ContinuousClock.now < deadline {
                    if let read = await hooks.readNow(field), read.field == field { first = read; break }
                    try? await Task.sleep(for: .milliseconds(40))
                }
            } else {
                first = await hooks.readNow(field)
            }
            guard var fresh = first, fresh.field == field, fresh.selectionLength == 0,
                  !fresh.hasMarkedText else {
                Self.log("revert: no usable read")
                return
            }
            // A word picked in the menu under a fix (not Command+Z, not the revert shortcut).
            let menuPick = CommandZWindow.endsAfterRevert(pickedID: id, commandZ: reach)
            var id = id
            if let window = reach {
                switch window.target(reading: fresh.before, after: fresh.after, selectionLength: fresh.selectionLength,
                                     history: &history, field: field) {
                case .newestMatching:
                    break
                case .fix(let fix):
                    id = fix.id
                    Self.log("command-z: newest fix in reach (\(fix.tail.count) after it)")
                case .none(let why):
                    Self.log("command-z: not Hunch's (\(why))")
                    return
                }
            }
            let snapshot = menuSnapshot.flatMap { $0.field == field ? (fix: $0.fix, home: $0.home) : nil }
            menuSnapshot = nil
            let candidate: RevertCandidate
            switch history.revertCandidate(field: field, id: id, before: fresh.before, after: fresh.after,
                                           menuSnapshot: snapshot) {
            case .success(let found):
                candidate = found
            case .failure(.nothingMatches):
                Self.log("revert: nothing matches the field")
                return
            case .failure:
                Self.log("revert: the field changed")
                return
            }
            let fix = candidate.fix
            if candidate.caretBack > 0 {
                guard let moved = await caretBackToEnd(field: field, home: candidate.home, fix: fix, from: fresh,
                                                       app: app) else {
                    return
                }
                fresh = moved
            }
            let target = word ?? fix.original
            let plan: CatchUpPlan
            switch FixHistory<FieldID>.revertStep(fix, before: fresh.before, to: word) {
            case .success(let made):
                plan = made
            case .failure(.fixItselfPicked):
                Self.log("revert: the fix itself picked")
                return
            case .failure:
                history.remove(id: fix.id)
                Self.log("revert: text around the fix changed")
                return
            }
            // Waiting for the host and walking the caret back may have used most of the hold: a
            // fresh one (it extends the running hold) covers the replacement. From here the text changes:
            // Command+Z is no longer given back.
            giveBack = nil
            if reach != nil { hooks.commandZUsed() }
            hooks.holdKeys()
            // Short tails: delete back to the word and type it again with what follows, the way
            // automatic fixes go in (works in every host, Chromium too). Long ones: select it.
            let done = plan.keyboardAllowed
                ? await retypeBehindCaret(plan, fresh: fresh, field: field, app: app, policy: policy)
                : await replaceBehindCaret(plan, fresh: fresh, app: app, policy: policy)
            guard done else {
                Self.log("revert: not applied")
                return
            }
            undo.reset()
            disarmUndo()
            let isRevert = target == fix.original
            if isRevert {
                history.remove(id: fix.id)
                editApplied(field: field, after: plan.fixedBefore(fresh.before), from: plan.span,
                            to: plan.replacement + plan.tail)
                reverted(fix, field: field, after: plan.fixedBefore(fresh.before))
                onFixMoment?(-1, field)
            } else {
                // Still a fix of what was typed: kept, so it can be changed again.
                history.replace(id: fix.id, with: target)
                editApplied(field: field, after: plan.fixedBefore(fresh.before), from: plan.span,
                            to: plan.replacement + plan.tail, historyDone: true)
                changed(fix, to: target)
            }
            // A pick in the menu under a word is the user's own edit: Command+Z is the app's again.
            // (Not a Command+Z that picked an older fix in reach: `editApplied` reopened its window, so
            // a second Command+Z steps back again.)
            if menuPick { endCommandZ("menu pick") }
            Self.log("revert: applied (\(isRevert ? "reverted" : "changed") \(fix.automatic ? "automatic" : "taken") fix, "
                     + "\(plan.tailCharacters) after it)")
        }
    }

    /// A fix was changed to another word the user picked or typed: the word as typed was a slip,
    /// just not for the fix Hunch chose. Not a rejection (the word stays fixable, so "learn from
    /// rejected fixes" hears nothing); the personal slip list hears the word and the right fix, like
    /// a fix kept (one word to one word only).
    func changed(_ fix: RecordedFix, to word: String) {
        guard FixHistory<FieldID>.isSingleWord(fix.original), FixHistory<FieldID>.isSingleWord(word) else { return }
        learning?.noteFixKept(word: fix.original, fix: word)
    }

    /// A fix was put back. The word isn't fixed again in this field (like Escape or Backspace). An
    /// automatic fix of one word counts for "learn from rejected fixes" by that feature's own rule:
    /// with a word typed after it already, it is a clean rejection now (undo, then type on);
    /// otherwise it is watched like a Backspace undo (type on, or leave with it kept). A fix taken
    /// with Tab or catch-up was the user's own pick: nothing is learned.
    private func reverted(_ fix: RecordedFix, field: FieldID, after: String) {
        // The words it changed stay as typed here, also inside a fix over several words ("and nata"
        // → "and that": "nata"). Only capitals changed: capitals keep being fixed, nothing is learned.
        let changed = UndoneFix.changedWords(original: fix.original, replacement: fix.replacement)
        guard !changed.isEmpty else { return }
        for c in changed { restoredWords.insert(field: field, word: c.word) }
        guard fix.automatic else { return }
        if FixHistory<FieldID>.typedOnAfter(fix) {
            fixRejected(fix.original, field: field, fix: fix.replacement)
        } else {
            rejections.fixApplied(field: field, beforeFix: after, word: fix.original, fix: fix.replacement,
                                  trailing: String(fix.tail))
            rejections.undone(field: field, word: fix.original)
        }
    }


    func publishRevertWaiting() {
        var waiting = false
        if revertKeyOn, let field = history.trackedField, let home = history.home {
            waiting = !history.matching(field: field, before: home).isEmpty
        }
        guard waiting != revertWaiting else { return }
        revertWaiting = waiting
        hooks.setRevertWaiting(waiting)
    }

    /// Deletes `plan.span` before the caret and types the new word and the tail again. True when
    /// the field then shows it.
    private func retypeBehindCaret(_ plan: CatchUpPlan, fresh: TextContext, field: FieldID, app: AppIdentity,
                                   policy: AppPolicy) async -> Bool {
        guard let shown = await replaceTail(original: fresh.before, deleting: plan.span.count,
                                            typing: plan.replacement + plan.tail,
                                            expecting: plan.fixedBefore(fresh.before),
                                            field: field, app: app, policy: policy, what: "revert") else {
            return false
        }
        await highlight(field: field, back: plan.replacement.utf16.count + plan.tailUTF16,
                        length: plan.replacement.utf16.count, when: shown)
        return true
    }
}
