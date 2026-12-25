import CoreGraphics
import Foundation
import HunchCore
import HunchFocus
import HunchOverlay
import HunchHistory
import HunchText

/// The whole-field rewrite (Strong): a pause sends the paragraph to the model, and its changes go in.
extension AutocorrectFollowUp {
    // MARK: Whole-field rewrite (Strong)

    /// The last pass that went in, for putting it all back at once (Control+Shift+Z).
    struct PassRecord {
        var field: FieldID
        var ids: Set<Int>
        /// Text before the changed stretch, the stretch as typed, and as the pass left it.
        var head: String
        var old: String
        var new: String
    }

    /// A pause (Strong strength): the model rereads the sentences of the caret's paragraph not
    /// checked yet, and the changes `FieldRewrite` allows go in, each word underlined like any fix.
    /// Keys are not held while the model works; changes go in only where the field still holds the
    /// text they were made for. `generate` answers with the model's copy of the target (nil: none).
    /// The model sees Hunch's own automatic fixes in the target as they were typed
    /// (`RewriteOwnFixes`): its answer may replace such a fix; where it agrees, nothing changes.
    /// `score`: where the model's real word was blocked over such a fix by slip cost or word count,
    /// the readings scored after the pass (`RewriteOwnFixes.arbitrate`); nil: the rule decides.
    func rewriteAtPause(_ context: TextContext, policy: AppPolicy, options: RewriteOptions,
                        lastKey: ContinuousClock.Instant,
                        generate: @escaping @MainActor (RewriteTarget) async -> String?,
                        score: (@MainActor (RewriteTarget, String, [String]) async -> [Float]?)? = nil) {
        if rewriting { pauseMissed = true }
        guard looksBehindCaret(policy), Self.catchUpSurface(context.metadata.surface), !busy, !rewriting,
              choice == nil, context.selectionLength == 0, !context.hasMarkedText else { return }
        // A shortcode or macro half typed reads as noise to the model, and the pick replaces it: the read
        // after it starts the pause again.
        guard !OpenShortcode.isOpen(before: context.before) else { return }
        let field = context.field
        // Only Hunch's own change since the last correction: one visible correction per pause.
        guard !settledReread.holds(field: field, before: context.before) else { return }
        let checked = rewriteChecked?.field == field ? rewriteChecked?.before : nil
        guard let target = RewriteTarget.find(before: context.before, checked: checked) else { return }
        var options = options
        options.keptWords.formUnion(keptAsTyped(field: field))
        var echo = echoGuard?.field == field ? echoGuard!.state : RewriteEchoGuard()
        echo.noteRead(context.before)
        echoGuard = (field, echo)
        let sent = RewriteOwnFixes.asTyped(target, fixes: ownFixes(field: field, before: context.before))
        rewriting = true
        pauseMissed = false
        rewriteRun += 1
        let passRun = rewriteRun
        rewriteTask = Task { @MainActor in
            defer {
                if rewriteRun == passRun {
                    rewriting = false
                    rewriteTask = nil
                    if pauseMissed, !busy {
                        pauseMissed = false
                        onPauseMissed?()
                    }
                }
            }
            let spelling = Self.spelling
            let isKnown = options.isKnownWord ?? { !spelling.isMisspelled($0, languages: SpellLanguages.current) }
            let outcome = await StrongPass.run(
                sent: sent, options: options, isKnownWord: isKnown, isCommonWord: { CommonEnglish.contains($0) },
                keptRules: Self.keptRules, echo: { [self] in echoGuard?.field == field ? echoGuard?.state : nil },
                generate: generate,
                score: score.map { score -> (String, [String]) async -> [Float]? in
                    { head, continuations in await score(sent.target, head, continuations) }
                })
            let edits: [OwnFixEdit]
            let open: [RewriteEdit]
            switch outcome {
            case .noAnswer:
                Self.log("rewrite: no answer")
                return
            case .cancelled(let quietly):
                // Focus left meanwhile (`focusEnded` cancelled the pass): nothing from it is kept.
                if !quietly { Self.log("rewrite: focus left, pass dropped") }
                return
            case .edits(let made, let report):
                edits = made
                open = report.result.open.compactMap(sent.onCurrent)
                if report.scans > 1 {
                    SuggestionCoordinator.perf("strong pass: \(report.scans) scans (+\(Self.ms(report.laterScans)) ms)")
                }
                for s in report.scored {
                    let d = s.dispute
                    Self.log("rewrite: own fix \(d.kind.rawValue) " + zip(d.readings, s.scores).map { "\($0.0) \(String(format: "%.1f", $0.1))" }
                        .joined(separator: " / ") + " → \(s.chosen)")
                }
                if let scoring = report.scoring {
                    SuggestionCoordinator.perf("strong pass: scored \(report.scored.count) own-fix readings in "
                                               + "\(Self.ms(scoring)) ms, \(report.overruled) overruled")
                }
                Self.log("rewrite: \(report.changes) changes (\(report.overOwnFixes) over \(sent.placed.count) own "
                         + "fixes sent as typed), \(report.result.rejected.count) thrown out ("
                         + Set(report.result.rejected.map(\.reason.rawValue)).sorted().joined(separator: ", ") + ")")
                if report.echoesDropped > 0 {
                    Self.log("rewrite: \(report.echoesDropped) changes the field already got or turned back, not made again")
                }
            }
            func perf(_ outcome: String) {
                SuggestionCoordinator.perf("strong pass: \(outcome), \(SuggestionCoordinator.ms(since: lastKey)) ms after the last key")
            }
            if underlinesOnly(policy) {
                let marked = noteReread(edits.filter { !$0.revertsFix }.map(\.edit) + open, original: context.before, field: field)
                rewriteChecked = (field, context.before)
                perf("underlined \(marked)")
                return
            }
            // Before the changes go in: these follow them like any earlier word.
            if marksOpenWords(policy), !open.isEmpty { noteReread(open, original: context.before, field: field) }
            guard !edits.isEmpty else {
                rewriteChecked = (field, context.before)
                perf("no changes")
                return
            }
            guard !busy, choice == nil else {
                perf("dropped (autocorrect busy)")
                return
            }
            run(field: field) { [self] in
                let shown = await applyPass(edits, original: context.before, field: field, app: context.app, policy: policy)
                perf(shown == nil ? "dropped at apply" : "applied \(edits.count) changes")
                return shown
            }
        }
    }

    /// Own fixes the model kept as typed that the pass takes back: a typed real word (measured
    /// 2026-11-15), and a fix fix-as-you-type was unsure of (2026-11-16, `docs/features/autocorrect-rewrite.md`).
    private nonisolated static let keptRules: RewriteOwnFixes.KeptTypedRules = RewriteOwnFixes.KeptTypedRules.app.union(.unsureFix)

    /// Checks the words a rewrite pass puts in place of Hunch's own fixes when the pass has no
    /// spell check of its own (`RewriteOptions.isKnownWord`, which has the user's learned words).
    private static let spelling = SystemSpellChecker.cached()

    /// Hunch's automatic fixes still in the field before the caret (not undone, not retyped).
    private func ownFixes(field: FieldID, before: String) -> [OwnFix] {
        OwnFix.automatic(in: history.matching(field: field, before: before), before: before)
    }

    /// Puts a pass's changes in as one edit at the caret: deletes back to the first change and types
    /// the corrected stretch (as automatic fixes go in), then records each change for its underline.
    private func applyPass(_ passEdits: [OwnFixEdit], original: String, field: FieldID, app: AppIdentity,
                           policy: AppPolicy) async -> String? {
        guard let fresh = await holdAndRead(field) else {
            Self.log("rewrite: no usable read")
            return nil
        }
        guard !OpenShortcode.isOpen(before: fresh.before) else {
            Self.log("rewrite: a shortcode was begun since the pass, nothing applied")
            return nil
        }
        let plan: PassPlan
        switch PassPlan.make(passEdits, original: original, fresh: fresh.before) {
        case .success(let made):
            plan = made
        case .failure(let skip):
            switch skip {
            case .fieldChanged: Self.log("rewrite: the field changed, nothing applied")
            case .stretchTooLong: Self.log("rewrite: stretch too long to retype")
            case .lineBreak: Self.log("rewrite: a line break was typed since the pass, nothing applied")
            case .noChange:
                Self.log("rewrite: the changes leave the text as it is, nothing applied")
                rewriteChecked = (field, fresh.before)
            case .tooMuchTyped: break
            }
            return nil
        }
        let (edits, head, old, new, after) = (plan.edits, plan.head, plan.old, plan.new, plan.after)
        guard stillHolding("rewrite") else { return nil }
        guard let shown = await replaceTail(original: fresh.before, deleting: old.count, typing: new, expecting: after,
                                            field: field, app: app, policy: policy, what: "rewrite") else { return nil }
        // Each change on its own underline, recorded in order on the text as it was then.
        var ids = Set<Int>()
        var nearestID: Int?  // the last change's entry (changes run left to right)
        for step in plan.steps {
            nearestID = nil
            noteOpenWords(follow: step, field: field)
            // A change over Hunch's own fix replaces that fix's entry; undo gives back what was typed.
            // Hunch's change, not the user's: it says nothing about whether they wanted the fix.
            for id in step.removes {
                if let fix = history.entry(id: id) {
                    rejections.takenOverByReread(word: fix.original, fix: fix.replacement)
                }
                history.remove(id: id)
            }
            switch step.entry {
            case .takeBack(let from, let to)?:
                // Taken back: no underline; the other entries follow the change.
                history.rewriteEnd(from: from, to: to)
            case .record(let beforeFix, let original, let replacement, let tail, let typed)?:
                if let id = history.record(field: field, beforeFix: beforeFix, original: original,
                                           replacement: replacement, tail: tail, automatic: true, typed: typed) {
                    ids.insert(id)
                    nearestID = id
                }
            case nil:
                break
            }
        }
        editApplied(field: field, after: after, from: old, to: new, historyDone: true, openDone: true)
        onFixMoment?(1, field)
        lastPass = PassRecord(field: field, ids: ids, head: head, old: old, new: new)
        var echo = echoGuard?.field == field ? echoGuard!.state : RewriteEchoGuard()
        echo.noteApplied(edits, head: head, typed: new)
        echoGuard = (field, echo)
        rewriteChecked = (field, after)
        settledReread.passApplied(field: field, original: original, fresh: fresh.before, after: after)
        undo.reset()
        disarmUndo()
        Self.log("rewrite: applied \(edits.count) changes (retyped \(old.count) → \(new.count))")
        // Backspace takes back only a change in the word at the caret: with more than one change, that
        // one alone (the others stay for Command+Z); a change further back, none.
        switch plan.backspaceUndo {
        case .nearestOnly(let s):
            undo.applied(field: field, beforeFix: s.beforeFix, original: s.original, fix: s.fix, trailing: s.trailing)
            armBackspaceUndo(after: "reread, nearest change")
            undoPass = lastPass
            undoNearestOnly = true
            undoNearestID = nearestID
        case .whole(let s):
            undo.applied(field: field, beforeFix: s.beforeFix, original: s.original, fix: s.fix, trailing: s.trailing)
            armBackspaceUndo(after: "reread")
            undoPass = lastPass
        case .notAtCaret:
            Self.log("undo: reread change not at the caret, Backspace stays a delete")
        case .unavailable:
            break
        }
        // Only the words the pass changed, not the whole stretch it retyped.
        await highlight(field: field, spans: plan.changedSpans.map { ($0.back, $0.length) }, tone: .fixed, when: shown)
        return after
    }

    /// Control+Shift+Z right after a pass (its fixes the newest): everything the pass changed goes back,
    /// with what was typed after it kept. The words put back stay as typed in this field.
    func revertPass(_ pass: PassRecord, app: AppIdentity, policy: AppPolicy) {
        guard !busy else { return }
        busy = true
        marks.clear()
        Task { @MainActor in
            defer { finish(field: pass.field) }
            guard let fresh = await hooks.readNow(pass.field), fresh.field == pass.field, fresh.selectionLength == 0,
                  !fresh.hasMarkedText else {
                Self.log("revert pass: the field changed")
                return
            }
            let tail: String
            switch PassPlan.revertTail(before: fresh.before, head: pass.head, new: pass.new) {
            case .success(let typed):
                tail = typed
            case .failure(.fieldChanged):
                Self.log("revert pass: the field changed")
                return
            case .failure:
                Self.log("revert pass: too much typed since (or a line break)")
                return
            }
            hooks.holdKeys()
            guard stillHolding("revert pass") else { return }
            let restored = pass.head + pass.old + tail
            guard await replaceTail(original: fresh.before, deleting: pass.new.count + tail.count, typing: pass.old + tail,
                                    expecting: restored, field: pass.field, app: app, policy: policy,
                                    what: "revert pass") != nil else { return }
            for id in pass.ids {
                if let fix = history.entry(id: id) {
                    for w in UndoneFix.keptWords(original: fix.original, replacement: fix.replacement) {
                        restoredWords.insert(field: pass.field, word: w)
                    }
                }
                history.remove(id: id)
            }
            editApplied(field: pass.field, after: restored, from: pass.new + tail, to: pass.old + tail, historyDone: true)
            onFixMoment?(-1, pass.field)
            lastPass = nil
            rewriteChecked = (pass.field, restored)
            Self.log("revert pass: \(pass.ids.count) changes put back")
        }
    }
}
