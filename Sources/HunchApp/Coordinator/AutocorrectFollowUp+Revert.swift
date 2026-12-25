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
    func caretBackToEnd(field: FieldID, home: String, fix: RecordedFix, from read: TextContext,
                                app: AppIdentity) async -> TextContext? {
        let atHome: (TextContext) -> Bool = {
            $0.selectionLength == 0 && CatchUpPlan.unchanged(before: $0.before, originalBefore: home)
        }
        let utf16 = CaretMove.text(home: home, before: read.before, after: read.after)?.utf16.count
            ?? home.utf16.count - read.before.utf16.count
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

    /// A word was picked in the bubble over an underlined word: another candidate, or the word as typed.
    /// Nil: ✕, a word not fixed stays as typed.
    func changeMarked(id: Int, to word: String?, field: FieldID?, app: AppIdentity?, policy: AppPolicy?) {
        guard let word else {
            leaveAsTyped(id: id)
            return
        }
        guard !busy else {
            Self.log("revert: busy, menu choice dropped")
            return
        }
        hooks.holdKeys()
        if id >= FixHistory<FieldID>.firstOpenID {
            pickOpen(id: id, word: word, field: field, app: app, policy: policy)
        } else {
            revert(id: id, to: word, field: field, app: app, policy: policy)
        }
    }

    /// What the bubble over word `id` offers: its guesses, or, for a fixed one, the word as typed and the
    /// other words it could be (`alternatives` gets the typed word, the text before it and the fix in place).
    func choices(id: Int, alternatives: (_ typed: String, _ head: String, _ current: String) -> [String]) -> FixChoices? {
        if let open = openWords.entry(id: id) {
            guard let home = openWords.home, home.hasSuffix(open.span) else { return nil }
            return FixChoices(typed: open.original, alternatives: open.guesses, isOpen: true)
        }
        guard let fix = history.entry(id: id), let home = history.home, home.hasSuffix(fix.span),
              let field = history.trackedField else { return nil }
        menuSnapshot = (field, fix, home)
        let head = String(home.dropLast(fix.span.count))
        let others = FixHistory<FieldID>.isSingleWord(fix.original)
            ? FixHistory<FieldID>.near(alternatives(fix.original, head, fix.replacement), to: fix.original) : []
        return FixChoices(typed: fix.original, alternatives: others)
    }

    /// The bubble over a word is open: no suggestion next to it.
    var isOfferingFix: Bool { hooks.isOfferingFix() }

    /// Whether word `id` is still followed in the field.
    func isTracked(id: Int) -> Bool { history.entry(id: id) != nil || openWords.entry(id: id) != nil }

    /// Puts back fix `id` (nil: the newest still there), or puts `word` in its place. Checks the
    /// field holds exactly the fix and what was typed after it, with the text before it unchanged;
    /// the caret, moved back over unchanged text (a click into the word), goes back to the end
    /// first. Anything else: nothing.
    /// `giveBackIfUntouched`: called when the revert stops before typing anything (Command+Z goes to
    /// the app then); never once it started changing the text.
    /// `reach`: Command+Z's window (`CommandZWindow`), checked against the fresh read: typed on since
    /// Hunch's change, only the newest fix in reach goes back; out of reach, nothing (the app's undo).
    func revert(id: Int?, to word: String? = nil, field: FieldID?, app: AppIdentity?,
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
            guard var fresh = await hooks.readNow(field), fresh.field == field, fresh.selectionLength == 0,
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
            // Far behind the end of the text, the click put the caret in the word: changed right there.
            if menuPick, Self.isFar(fix), let word {
                guard await changeInPlace(fix, to: word, home: candidate.home, fresh: fresh, field: field, app: app,
                                          policy: policy, tone: word == fix.original ? .putBack : .fixed) else { return }
                menuPicked(fix, target: word, home: candidate.home, field: field)
                return
            }
            if candidate.caretBack > 0 {
                guard let moved = await caretBackToEnd(field: field, home: candidate.home, fix: fix, from: fresh,
                                                       app: app) else {
                    return
                }
                fresh = moved
            }
            let target = word ?? fix.original
            // Back to the word as typed: the grey pulse. Another word picked in the menu: a fix.
            let tone: FixPulse.Tone = target == fix.original ? .putBack : .fixed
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
                ? await retypeBehindCaret(plan, fresh: fresh, field: field, app: app, policy: policy, tone: tone)
                : await replaceBehindCaret(plan, fresh: fresh, app: app, policy: policy, tone: tone)
            guard done else {
                Self.log("revert: not applied")
                return
            }
            let isRevert = target == fix.original
            changedFix(fix, target: target, after: plan.fixedBefore(fresh.before), from: plan.span,
                       to: plan.replacement + plan.tail, field: field)
            // A pick in the menu under a word is the user's own edit: Command+Z is the app's again.
            // (Not a Command+Z that picked an older fix in reach: `editApplied` reopened its window, so
            // a second Command+Z steps back again.)
            if menuPick { endCommandZ("menu pick") }
            Self.log("revert: applied (\(isRevert ? "reverted" : "changed") \(fix.automatic ? "automatic" : "taken") fix, "
                     + "\(plan.tailCharacters) after it)")
        }
    }

    /// The bookkeeping for a fix put back or changed to `target`: `from`, at the end of the text, is now `to`.
    private func changedFix(_ fix: RecordedFix, target: String, after: String, from: String, to: String, field: FieldID) {
        undo.reset()
        disarmUndo()
        if target == fix.original {
            history.remove(id: fix.id)
            editApplied(field: field, after: after, from: from, to: to)
            reverted(fix, field: field, after: after)
            onFixMoment?(-1, field)
        } else {
            // Still a fix of what was typed: kept, so it can be changed again.
            history.replace(id: fix.id, with: target)
            editApplied(field: field, after: after, from: from, to: to, historyDone: true)
            changed(fix, to: target)
        }
    }

    /// The same after a change in place (`changeInPlace`).
    private func menuPicked(_ fix: RecordedFix, target: String, home: String, field: FieldID) {
        let to = target + fix.tail
        changedFix(fix, target: target, after: String(home.dropLast(fix.span.count)) + to, from: fix.span, to: to, field: field)
        endCommandZ("menu pick")
        Self.log("revert: applied in place (\(fix.tail.count) after it)")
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
    func retypeBehindCaret(_ plan: CatchUpPlan, fresh: TextContext, field: FieldID, app: AppIdentity,
                                   policy: AppPolicy, tone: FixPulse.Tone) async -> Bool {
        guard let shown = await replaceTail(original: fresh.before, deleting: plan.span.count,
                                            typing: plan.replacement + plan.tail,
                                            expecting: plan.fixedBefore(fresh.before),
                                            field: field, app: app, policy: policy, what: "revert") else {
            return false
        }
        await highlight(field: field, back: plan.replacement.utf16.count + plan.tailUTF16,
                        length: plan.replacement.utf16.count, tone: tone, when: shown)
        return true
    }
}
