import CoreGraphics
import Foundation
import HunchCore
import HunchFocus
import HunchOverlay
import HunchHistory
import HunchText

/// Changing the host's text: replacing a word behind the caret, holding keys and reading, and finishing up.
extension AutocorrectFollowUp {
    // MARK: Replacing a word behind the caret

    /// Replaces `plan.word` (ending `plan.tail` before the caret) with `plan.replacement` and puts the
    /// caret back. True when done and seen in the field. Never types unless the check before passed.
    func replaceBehindCaret(_ plan: CatchUpPlan, fresh: TextContext, app: AppIdentity,
                            policy: AppPolicy, tone: FixPulse.Tone = .fixed) async -> Bool {
        let field = fresh.field
        switch await hooks.selectBehindCaret(field, plan.span, plan.word) {
        case .success(let caret):
            return await finishAXReplacement(plan, caret: caret, fresh: fresh, app: app, policy: policy, tone: tone)
        case .failure(.textDiffers):
            Self.log("catch-up: field text differs, nothing done")
            return false
        case .failure(.gone):
            Self.log("catch-up: focus moved before the selection")
            return false
        case .failure(.refused):
            Self.log("catch-up: selection refused, trying arrow keys")
        }
        // The host refused the selection: make sure it left none behind before pressing keys (hosts
        // that apply a selection late get a moment to apply it and the restore).
        try? await Task.sleep(for: .milliseconds(120))
        guard let settled = await awaitRead(field, until: { $0.selectionLength == 0 }),
              CatchUpPlan.unchanged(before: settled.before, originalBefore: fresh.before) else {
            Self.log("catch-up: field changed after the refused selection")
            return false
        }
        guard plan.keyboardAllowed else {
            Self.log("catch-up: too far back for arrow keys")
            return false
        }
        return await keyboardReplacement(plan, fresh: fresh, app: app, policy: policy, tone: tone)
    }

    private func finishAXReplacement(_ plan: CatchUpPlan, caret: Int, fresh: TextContext, app: AppIdentity,
                                     policy: AppPolicy, tone: FixPulse.Tone) async -> Bool {
        let field = fresh.field
        guard hooks.isHoldingKeys() else {
            Self.log("catch-up: key hold ran out before typing")
            // The hold timed out: the user's keys would land in the selection. Put the caret back.
            _ = await hooks.placeCaret(field, caret, plan.span, 0, 0)
            return false
        }
        typedAt = .now
        let outcome = await inserter.insert(plan.replacement, into: app, mode: policy.insertion,
                                            chunkSize: policy.injectionChunkSize ?? 16,
                                            workarounds: policy.insertionWorkarounds)
        if case .failed = outcome {
            Self.log("catch-up: typing the fix failed")
            _ = await hooks.placeCaret(field, caret, plan.span, 0, 0)
            return false
        }
        // Wait until the host shows the fix before moving the caret, or the move could land first.
        guard await awaitRead(field, until: {
            $0.selectionLength == 0 && plan.replacementTyped(before: $0.before, after: $0.after, originalBefore: fresh.before)
        }) != nil else {
            Self.log("catch-up: typed fix not seen")
            return false
        }
        let location = caret - plan.wordUTF16 + plan.replacement.utf16.count
        switch await hooks.placeCaret(field, location, plan.replacement + plan.tail,
                                      plan.replacement.utf16.count + plan.tailUTF16, plan.replacement.utf16.count) {
        case .success(let rect):
            if let rect { drawPulse([rect], tone: tone) } else { Self.log("highlight: no bounds after catch-up in \(app.bundleID)") }
            return true
        case .failure:
            // The host took the selection but not the caret move: walk back with the arrow keys.
            for _ in 0..<plan.tailCharacters where !hooks.pressKey(Self.rightArrow, false, app) { return false }
            guard let back = await awaitRead(field, until: {
                $0.selectionLength == 0 && plan.caretRestored(before: $0.before, originalBefore: fresh.before)
            }) else {
                Self.log("catch-up: fix typed, caret not back after it")
                return false
            }
            await highlight(field: field, back: plan.replacement.utf16.count + plan.tailUTF16,
                            length: plan.replacement.utf16.count, tone: tone, when: back)
            return true
        }
    }

    /// Left over the tail, Shift+Left over the word, check, type the fix, Right over the tail, check.
    private func keyboardReplacement(_ plan: CatchUpPlan, fresh: TextContext, app: AppIdentity,
                                     policy: AppPolicy, tone: FixPulse.Tone) async -> Bool {
        let field = fresh.field
        for _ in 0..<plan.tailCharacters where !hooks.pressKey(Self.leftArrow, false, app) {
            Self.log("catch-up: arrow key refused (secure input, or \(app.bundleID) not frontmost)")
            await walkBack(plan, fresh: fresh, app: app)
            return false
        }
        for _ in 0..<plan.wordCharacters where !hooks.pressKey(Self.leftArrow, true, app) {
            Self.log("catch-up: arrow key refused (secure input, or \(app.bundleID) not frontmost)")
            await walkBack(plan, fresh: fresh, app: app)
            return false
        }
        guard await awaitRead(field, until: {
            plan.wordSelected(before: $0.before, selected: $0.selectedText, after: $0.after, originalBefore: fresh.before)
        }) != nil, hooks.isHoldingKeys() else {
            Self.log("catch-up: arrow-key selection not confirmed, moving back")
            await walkBack(plan, fresh: fresh, app: app)
            return false
        }
        typedAt = .now
        let outcome = await inserter.insert(plan.replacement, into: app, mode: policy.insertion,
                                            chunkSize: policy.injectionChunkSize ?? 16,
                                            workarounds: policy.insertionWorkarounds)
        if case .failed = outcome {
            await walkBack(plan, fresh: fresh, app: app)
            return false
        }
        guard await awaitRead(field, until: {
            $0.selectionLength == 0 && plan.replacementTyped(before: $0.before, after: $0.after, originalBefore: fresh.before)
        }) != nil else {
            Self.log("catch-up: typed fix not seen")
            return false
        }
        for _ in 0..<plan.tailCharacters where !hooks.pressKey(Self.rightArrow, false, app) { return false }
        guard let back = await awaitRead(field, until: {
            $0.selectionLength == 0 && plan.caretRestored(before: $0.before, originalBefore: fresh.before)
        }) else {
            Self.log("catch-up: caret not back after the fix")
            return false
        }
        await highlight(field: field, back: plan.replacement.utf16.count + plan.tailUTF16,
                        length: plan.replacement.utf16.count, tone: tone, when: back)
        return true
    }

    /// Undoes the arrow-key moves: Right collapses a selection at its end (the word's end), then
    /// Right over the tail. Logged when the caret doesn't end up where it started.
    private func walkBack(_ plan: CatchUpPlan, fresh: TextContext, app: AppIdentity) async {
        let field = fresh.field
        guard let now = await hooks.readNow(field) else { return }
        if CatchUpPlan.unchanged(before: now.before, originalBefore: fresh.before), now.selectionLength == 0 { return }
        // How far back the caret is: the tail still after it, or the tail plus a selected word.
        let presses = now.selectionLength > 0 ? 1 + plan.tailCharacters : plan.tailCharacters
        for _ in 0..<presses where !hooks.pressKey(Self.rightArrow, false, app) { break }
        if await awaitRead(field, until: {
            $0.selectionLength == 0 && CatchUpPlan.unchanged(before: $0.before, originalBefore: fresh.before)
        }) == nil {
            Self.log("catch-up: caret may not be back where it was")
        }
    }

    // MARK: Helpers

    /// The read an edit starts from, with the key hold started afresh for the edit itself: waiting for
    /// the model before it must not eat into the hold's time limit (`KeyHoldQueue.maxHoldNanoseconds`).
    func holdAndRead(_ field: FieldID) async -> TextContext? {
        hooks.holdKeys()
        let started = ContinuousClock.now
        // A read that comes back empty (a slow host such as an Electron app with a long text, the
        // read's time limit passed) is tried again while the hold has time left (2026-12-04: passes
        // in the Claude app dropped at apply twice in a row).
        var read = await hooks.readNow(field)
        var tries = 1
        while read == nil, tries < Self.readTries, ContinuousClock.now - started < Self.readRetryWindow {
            read = await hooks.readNow(field)
            tries += 1
        }
        let ms = SuggestionCoordinator.ms(since: started)
        guard let fresh = read else {
            Self.log("read: none after \(tries) tries, \(ms) ms")
            return nil
        }
        guard fresh.field == field else { Self.log("read: another field (\(ms) ms)"); return nil }
        guard fresh.selectionLength == 0 else { Self.log("read: text selected (\(ms) ms)"); return nil }
        guard !fresh.hasMarkedText else { Self.log("read: marked text (\(ms) ms)"); return nil }
        if tries > 1 { Self.log("read: took \(tries) tries, \(ms) ms") }
        return fresh
    }

    /// Reads `holdAndRead` tries, within this time from the first (the key hold lasts 1.5 s).
    private static let readTries = 3
    private static let readRetryWindow: Duration = .milliseconds(700)

    /// Typing goes out only while the user's keys are still held: a hold that ran out has let their
    /// keys through, and synthesized keys would land among them.
    func stillHolding(_ what: String) -> Bool {
        guard hooks.isHoldingKeys() else {
            Self.log("\(what): key hold ran out before typing")
            return false
        }
        return true
    }

    /// Reads the field directly until `done` accepts a read; nil after `stepWait`.
    /// The one way fixes, undos and rereads change text at the caret: deletes `count` characters back,
    /// types `typed`, and waits for the field to show `expected` before the caret. The read showing it,
    /// or nil. When the host refused partway, the text is put back as it was where the read shows it
    /// half changed (`TailReplaceRecovery`), so a word is never left deleted.
    func replaceTail(original: String, deleting count: Int, typing typed: String, expecting expected: String,
                     field: FieldID, app: AppIdentity, policy: AppPolicy, what: String) async -> TextContext? {
        typedAt = .now
        let outcome = await inserter.replace(deletingBackward: count, with: typed, into: app, mode: policy.insertion,
                                             chunkSize: policy.injectionChunkSize ?? 16,
                                             workarounds: policy.insertionWorkarounds, pauses: false)
        if case .failed(let reason) = outcome {
            Self.log("\(what): typing refused (\(reason))")
            await putBack(original: original, deleted: String(original.suffix(count)), typed: typed,
                          field: field, app: app, policy: policy, what: what)
            return nil
        }
        if let shown = await awaitRead(field, until: {
            CatchUpPlan.unchanged(before: $0.before, originalBefore: expected)
        }) {
            return shown
        }
        // Not seen in time: fresh reads decide. The edit may have landed late (then the caller's
        // undo and history still get it), or stopped partway (then the text goes back as it was), so
        // letters are never lost silently (2026-12-12 TextEdit burst).
        let deleted = String(original.suffix(count))
        guard let (now, outcome) = await settledOutcome(original: original, deleted: deleted, typed: typed,
                                                        expected: expected, field: field) else {
            Self.log("\(what): not seen in the field, no read after")
            return nil
        }
        switch outcome {
        case .landed:
            Self.log("\(what): seen late in the field")
            return now
        case let .putBack(deleteCount, text):
            Self.log("\(what): not seen in the field, half done")
            await typeBack(deleteCount: deleteCount, text: text, app: app, policy: policy, what: what)
            // The same reread would fail here the same way at every pause.
            if what == "rewrite" { rewriteChecked = (field, original) }
            return nil
        case .leave:
            Self.log("\(what): not seen in the field")
            return nil
        }
    }

    /// Where an edit that wasn't seen in time ended up. A half-done one counts only once the field stops
    /// changing (`TailReplaceRecovery.Settling`): a slow host may still be typing it, and putting the old
    /// text back then would leave both. Nil without a usable read.
    private func settledOutcome(original: String, deleted: String, typed: String, expected: String,
                                field: FieldID) async -> (read: TextContext, outcome: TailReplaceRecovery.Timeout)? {
        let started = ContinuousClock.now
        var settling = TailReplaceRecovery.Settling()
        while true {
            guard let now = await hooks.readNow(field), now.field == field, now.selectionLength == 0,
                  !now.hasMarkedText else { return nil }
            let outcome = TailReplaceRecovery.afterTimeout(original: original, deleted: deleted, typed: typed,
                                                           expected: expected, now: now.before)
            let elapsed = (ContinuousClock.now - started) / .seconds(1)
            guard case .putBack = outcome else { return (now, outcome) }
            if settling.isSettled(now.before, at: elapsed) { return (now, outcome) }
            // Changing all this time: nothing is typed over it.
            if elapsed > Self.recoveryLimit { return (now, .leave) }
            try? await Task.sleep(for: Self.pollInterval)
        }
    }

    /// Longest `settledOutcome` watches a field that keeps changing (keys are held at most 1.5 s in all), in seconds.
    private static let recoveryLimit = 0.8

    /// After a refused edit: restores the text before the caret when the field shows it half changed.
    private func putBack(original: String, deleted: String, typed: String, field: FieldID, app: AppIdentity,
                         policy: AppPolicy, what: String) async {
        try? await Task.sleep(for: Self.pollInterval)
        let expected = String(original.dropLast(deleted.count)) + typed
        guard case let (_, .putBack(deleteCount, text))? = await settledOutcome(
            original: original, deleted: deleted, typed: typed, expected: expected, field: field) else { return }
        await typeBack(deleteCount: deleteCount, text: text, app: app, policy: policy, what: what)
    }

    private func typeBack(deleteCount: Int, text: String, app: AppIdentity, policy: AppPolicy, what: String) async {
        let outcome = await inserter.replace(deletingBackward: deleteCount, with: text, into: app,
                                             mode: policy.insertion, chunkSize: policy.injectionChunkSize ?? 16,
                                             workarounds: policy.insertionWorkarounds, pauses: false)
        if case .failed(let reason) = outcome {
            Self.log("\(what): couldn't put the text back (\(reason))")
        } else {
            Self.log("\(what): put the text back after the refused edit")
        }
    }

    func awaitRead(_ field: FieldID, until done: (TextContext) -> Bool) async -> TextContext? {
        let deadline = ContinuousClock.now + Self.stepWait
        while ContinuousClock.now < deadline {
            if let read = await hooks.readNow(field), read.field == field, done(read) { return read }
            try? await Task.sleep(for: Self.pollInterval)
        }
        return nil
    }

    /// Pulses the line under the changed word. Logs why not when the host gives no bounds for it (host name only).
    func highlight(field: FieldID, back: Int, length: Int, tone: FixPulse.Tone, when read: TextContext) async {
        await highlight(field: field, spans: [(back, length)], tone: tone, when: read)
    }

    /// Pulses the line under each changed word (`back`: UTF-16 units from the caret to its start).
    func highlight(field: FieldID, spans: [(back: Int, length: Int)], tone: FixPulse.Tone,
                   when read: TextContext) async {
        guard read.selectionLength == 0 else { return }
        var rects: [CGRect] = []
        for span in spans {
            switch await hooks.boundsBehindCaret(field, span.back, span.length) {
            case .success(let rect):
                rects.append(rect)
            case .failure(let miss):
                Self.log("highlight: none (\(miss.rawValue)) in \(read.app.bundleID)")
                // Keys are held meanwhile: a host that doesn't answer isn't asked again for each word.
                if miss == .timedOut { return drawPulse(rects, tone: tone) }
            }
        }
        drawPulse(rects, tone: tone)
    }

    /// Draws the pulses and logs how long after the typing started they came (perf.log).
    func drawPulse(_ rects: [CGRect], tone: FixPulse.Tone) {
        guard !rects.isEmpty else { return }
        hooks.pulse(rects, tone)
        if let start = typedAt {
            let ms = Int((ContinuousClock.now - start) / .milliseconds(1))
            Self.log("pulse: \(rects.count) drawn \(ms) ms after typing")
        }
        typedAt = nil
    }

    func finish(field: FieldID) {
        busy = false
        marks.forgetRead()
        // Before the held keys go out: a quick second Command+Z among them is Hunch's too.
        publishCommandZ()
        publishRevertWaiting()
        marks.refresh(field: field)
        lastWaiting = !missed.isEmpty
        hooks.setCatchUpWaiting(lastWaiting && catchUpOn)
        // A Command+Z that came in meanwhile runs now, ahead of the keys held since (it releases them).
        if runPendingCommandZ() { return }
        hooks.releaseHeldKeys()
    }

    func publishWaiting(field: FieldID, before: String) {
        let waiting = catchUpOn && missed.newest(field: field, before: before) != nil
        guard waiting != lastWaiting else { return }
        lastWaiting = waiting
        hooks.setCatchUpWaiting(waiting)
    }

    func countSkips(_ words: [String]) {
        for word in words { learning?.noteCorrectionSkipped(word) }
    }

    /// Fields whose text is read and selected like a document's: not terminals (a screen dump),
    /// shell prompts or code.
    static func catchUpSurface(_ surface: SurfaceKind) -> Bool {
        switch surface {
        case .terminal, .agentPrompt, .shell, .code: false
        default: true
        }
    }

    static func log(_ line: String) { SuggestionCoordinator.perf("autocorrect " + line) }
    static func ms(_ d: Duration) -> Int { Int(d / .milliseconds(1)) }
}
