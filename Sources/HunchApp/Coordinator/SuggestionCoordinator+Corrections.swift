import AppKit
import Carbon.HIToolbox
import CoreText
import Foundation
import HunchCore
import HunchInput
import HunchMacros
import HunchGIF
import HunchEmoji
import HunchEngine
import HunchFocus
import HunchPrompt
import HunchHistory
import HunchOverlay
import HunchPolicy
import HunchScreen
import HunchSession
import HunchShell
import HunchText

/// Spelling corrections at the caret and the whole-field rewrite (Strong).
extension SuggestionCoordinator {
    // MARK: Whole-field rewrite (Strong)

    /// Every read restarts the pause: once the user stops typing for the set time (or right after a
    /// sentence end), the rewrite rereads the paragraph. Strong only: Light and Efficiency power mode
    /// never get here (`rewritesAtPauses`), and only with the local model.
    func scheduleRewrite(_ context: TextContext, policy: AppPolicy) {
        rewriteTimer?.cancel()
        rewriteTimer = nil
        let allowed = rereadGate.allows(before: context.before, after: context.after, sameField: rereadField == context.field)
        rereadField = context.field
        guard allowed else { return }
        guard let autocorrect, correctionMode(policy).rewritesAtPauses, autocorrect.looksBehindCaret(policy),
              AutocorrectFollowUp.catchUpSurface(context.metadata.surface), context.selectionLength == 0,
              !SpreadsheetFormula.isFormula(in: context),
              engine(policy) is any FieldRewriting,
              context.before.contains(where: \.isLetter) else { return }
        let last = context.before.last, previous = context.before.dropLast().last
        let sentenceEnd = last.map(\.isWhitespace) == true && previous.map { ".!?".contains($0) } == true
        let pause = min(max(settings().autocorrectRewritePause, HunchSettings.rewritePauseRange.lowerBound),
                        HunchSettings.rewritePauseRange.upperBound)
        let wait: Duration = sentenceEnd ? Self.rewriteSentenceBeat : .milliseconds(Int(pause * 1000))
        let lastKey = ContinuousClock.now
        rewriteTimer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled, let self, let latest = self.latestContext?.context,
                  latest.field == context.field, latest.before == context.before,
                  self.autocorrect?.isOfferingFix != true else { return }
            self.startRewrite(latest, policy: policy, lastKey: lastKey)
        }
    }

    /// `lastKey`: when the read that started the pause came in (about the user's last key), for the
    /// "strong pass:" lines in perf.log (outcome and how long after the last key the fix landed).
    private func startRewrite(_ context: TextContext, policy: AppPolicy, lastKey: ContinuousClock.Instant) {
        guard let autocorrect, correctionMode(policy).rewritesAtPauses else { return }
        var options = RewriteOptions()
        options.fixesCapitals = policy.autoCapitalizationAllowed && settings().autocorrectCapitalization
        options.fixesPunctuation = settings().fixPunctuation && policy.fixesPunctuation
        options.leavesShorthand = shorthandOutcome(policy: policy, field: context.field).leavesShorthand
        options.leavesQuotes = leavesQuotes(policy)
        // Names and terms on screen are never changed (the finder leaves them alone too).
        options.keptWords = screen?.screenWords(for: context.field, policy: policy,
                                                windowTitle: titleForWords(context)).words ?? []
        options.isKnownWord = (isMisspelled ?? screen?.isMisspelled).map { misspelled in { @Sendable word in !misspelled(word) } }
        let opts = options
        func request(_ target: RewriteTarget) -> RewriteRequest {
            RewriteRequest(target: target.text, before: target.before, after: context.after,
                           surface: context.metadata.surface, appName: context.app.localizedName,
                           fixesCapitals: opts.fixesCapitals, fixesPunctuation: opts.fixesPunctuation,
                           keepsShorthand: opts.leavesShorthand)
        }
        autocorrect.rewriteAtPause(context, policy: policy, options: options, lastKey: lastKey, generate: { [weak self] target in
            guard let self, self.correctionMode(policy).rewritesAtPauses,
                  let rewriter = self.engine(policy) as? any FieldRewriting else { return nil }
            let request = request(target)
            // The newest id: a suggestion request sent after this (the user typed again) cancels it.
            let started = ContinuousClock.now
            let pass: LocalRewriter.Pass
            do {
                pass = try await rewriter.rewrite(request, id: self.session.newestRequestID)
            } catch LocalRewriter.RewriteError.notLoaded {
                // Released while idle, and no suggestion request will reload it (suggestions off):
                // the pass reloads it itself, so the next pause in this field has the model again.
                if !(self.settings().enabled && policy.enabled) {
                    self.prewarmedField = nil
                    self.prewarmIfNewField(context, policy: policy, autocorrectOnly: true)
                }
                return nil
            } catch {
                // A newer request (the user typed again) took the model: the pass's work is lost.
                Self.perf("strong pass: cancelled after \(Self.ms(since: started)) ms, "
                          + "\(Self.ms(since: lastKey)) ms after the last key")
                return nil
            }
            Self.perf("rewrite pass \(Int((ContinuousClock.now - started) / .milliseconds(1))) ms, "
                      + "prompt \(pass.promptTokens) (reused \(pass.reusedTokens)), generated \(pass.generatedTokens)")
            return pass.revised
        }, score: { [weak self] target, head, continuations in
            // Right after the pass, on its own prompt cache; a newer request (the user typed) cancels it.
            guard let self, self.correctionMode(policy).rewritesAtPauses,
                  let rewriter = self.engine(policy) as? any FieldRewriting else { return nil }
            return try? await rewriter.score(request(target), head: head, continuations: continuations,
                                             id: self.session.newestRequestID)
        })
    }

    /// Handles again the newest read, skipped while autocorrect was changing the field, when it shows
    /// the text expected after the change.
    func replaySkippedRead(expectedBefore: String?) {
        guard let (context, geometry) = latestContext, autocorrect?.busy != true,
              autocorrect?.isChoosing != true else { return }
        if let expectedBefore, !CatchUpPlan.unchanged(before: context.before, originalBefore: expectedBefore) { return }
        handle(.context(context, geometry))
    }

    /// Fix quotes off: words in quotes aren't changed. "Underline it" changes nothing by itself, so there
    /// they are looked at like any other.
    private func leavesQuotes(_ policy: AppPolicy) -> Bool {
        policy.mistakeAction != .underline && !(policy.fixesQuotes ?? settings().autocorrectFixQuotes)
    }

    /// The finder rebuilt only when the learned-word set changes (it indexes those words).
    /// The shorthand switch is per app (gated globally, and off in a formal conversation), so it is set on a
    /// copy for each call (the cache is shared).
    /// The window title for autocorrect's protected names, while titles are allowed as context.
    func titleForWords(_ context: TextContext) -> String? {
        settings().windowTitleContextEnabled ? context.windowTitle : nil
    }

    func cachedFinder(_ make: () -> CorrectionFinder, policy: AppPolicy, field: FieldID,
                      bundleID: String, urlHost: String?, windowTitle: String? = nil) -> CorrectionFinder {
        let words = learningWordsSnapshot()
        var finder: CorrectionFinder
        if let cache = finderCache, cache.words == words {
            finder = cache.finder
        } else {
            finder = make()
            finderCache = (words, finder)
        }
        finder.modelFree = !correctionMode(policy).usesModel
        finder.leavesShorthand = shorthandOutcome(policy: policy, field: field).leavesShorthand
        finder.leavesQuotes = leavesQuotes(policy)
        finder.flagsQuotes = policy.mistakeAction == .fix && settings().autocorrectUnderlinesUnsure
        finder.fixesCapitals = policy.autoCapitalizationAllowed && settings().autocorrectCapitalization
        finder.fixesConfusedWords = settings().autocorrectFixConfusedWords && policy.fixConfusedWordsAllowed
        finder.textReplacements = TextReplacements.system()
        finder.appliesReplacements = policy.appliesTextReplacements && !finder.textReplacements.isEmpty
            && !HostTextReplacements.appliesItself(bundleID: bundleID)
        finder.fixesPunctuation = settings().fixPunctuation && policy.fixesPunctuation
        finder.doubleSpace = Self.doubleSpaceMode(bundleID: bundleID)
        finder.keyTiming = keyTimingSnapshot?()
        finder.slipProfile = slipProfileSnapshot?()
        finder.learnedHere = learnedHereSnapshot?(AppKey.make(bundleID: bundleID, urlHost: urlHost))
        finder.screenWords = screen?.screenWords(for: field, policy: policy, windowTitle: windowTitle) ?? .empty
        return finder
    }

    /// Two spaces: native text views apply macOS's "Add period with double-space" themselves (when it
    /// is on), so Hunch leaves them alone; elsewhere it makes the period when the system setting
    /// is on (default on) and otherwise just removes the extra space.
    static func doubleSpaceMode(bundleID: String) -> PunctuationFixer.DoubleSpace {
        if HostTextReplacements.appliesItself(bundleID: bundleID) { return .off }
        let enabled = UserDefaults.standard.object(forKey: "NSAutomaticPeriodSubstitutionEnabled") as? Bool ?? true
        return enabled ? .period : .collapse
    }

    private func learningWordsSnapshot() -> Set<String> { learnedWords?() ?? [] }

    // MARK: Corrections at the caret

    /// Autocorrect: the last word before the caret is misspelled → show the fix (word struck through,
    /// correction after it); Tab replaces it. True when correction mode took the context. Follows the
    /// app's or site's policy (base: the general autocorrect setting).
    func showCorrectionIfMisspelled(_ context: TextContext, geometry: CaretGeometry, policy: AppPolicy) -> Bool {
        guard policy.autocorrectEnabled, let makeFinder = corrections,
              CodeSurfaceRules.replacementsAllowed(surface: context.metadata.surface),
              !context.hasMarkedText, context.selectionLength == 0 else { return false }
        let finder = cachedFinder(makeFinder, policy: policy, field: context.field,
                                  bundleID: context.app.bundleID, urlHost: context.urlHost,
                                  windowTitle: titleForWords(context))
        autocorrect?.fixConfidence = { finder.confidence(typed: $0, fixed: $1) }
        // Strong: an unsure fix waits for the reread (`scheduleRewrite`'s conditions), so a term isn't changed
        // for a moment and nothing needs undoing.
        let rereads = correctionMode(policy).rewritesAtPauses && policy.mistakeAction == .fix
            && engine(policy) is any FieldRewriting && !SpreadsheetFormula.isFormula(in: context)
        autocorrect?.waitsForReread = rereads ? { finder.waitsForReread(typed: $0, fixed: $1) } : nil
        func dismissed(_ word: String) -> Bool {
            dismissedCorrections?.field == context.field
                && CorrectionGate.isDismissed(word, dismissed: dismissedCorrections?.words ?? [])
        }
        // A fast-Tab hold is active (the session knows; the releaser task outlives it).
        let holdingAccept = session.isHoldingAccept(now: .now)
        // Right after a suggestion was taken its words are the model's, not typed: no fixes. Words the
        // user types after it are theirs again (`AcceptedText`); a read that can't be matched to the
        // taken text keeps the old rule (nothing looked at for 2 s).
        let gate = CorrectionGate.words(
            before: context.before, caretAtLineEnd: context.caretAtLineEnd, caretPlaced: geometry.quality >= .derived,
            acceptedBefore: lastAccepted?.field == context.field ? lastAccepted?.before : nil,
            sinceAccept: lastAcceptAt.map { ContinuousClock.now - $0 },
            emojiDismissedHere: dismissedEmojiBefore?.field == context.field
                && dismissedEmojiBefore?.before == context.before,
            holdingAccept: holdingAccept)
        let wordsTyped = gate.looked
        let acceptedCount = gate.settledThrough
        // Fix automatically on fields read like a document: every word typed is looked at once, also
        // when no read came right after it (fast typing), and fixed behind the caret if need be. An
        // ambiguous word waits for the next one; then the model chooses (it replaces behind the
        // caret, so no caret geometry needed).
        if let autocorrect, autocorrect.looksBehindCaret(policy),
           AutocorrectFollowUp.catchUpSurface(context.metadata.surface) {
            guard !holdingAccept else { return false }
            let took = autocorrect.step(context, policy: policy, checkWords: wordsTyped, settledThrough: acceptedCount,
                                        finding: autoFixFinding(finder, field: context.field),
                                        alternatives: { finder.alternatives(for: $0, head: $1, current: $2, limit: 2) },
                                        score: { [weak self] head, continuations in
                await self?.scoreContinuations(context, head: head, continuations: continuations, policy: policy)
            })
            if took { send(.editBehindCaret) }
            return took
        }
        // "Underline it" where text can't be followed (terminals, code): nothing is shown.
        guard wordsTyped, policy.mistakeAction != .underline else { return false }
        guard let proposal = finder.proposal(before: context.before) else { return false }
        guard proposal.deleteCount <= context.before.count,
              !dismissed(proposal.misspelled),
              autocorrect?.wasRestored(field: context.field, proposal: proposal) != true
        else { return false }
        if let autocorrect, autocorrect.autoFix(context, proposal: proposal, policy: policy) {
            send(.editBehindCaret)
            return true
        }
        correctionSkips.shown(field: context.field, before: context.before, word: proposal.misspelled,
                             trailingCount: proposal.trailing.count)
        send(.escape(pauseBriefly: false))
        holdReleaser?.cancel()
        holdReleaser = nil
        showReplacement(ReplacementGhost(field: context.field, app: context.app, urlHost: context.urlHost,
                                         before: context.before, deleteCount: proposal.deleteCount,
                                         replacement: proposal.replacement + proposal.trailing,
                                         display: proposal.replacement,
                                         struckText: String(context.before.suffix(proposal.deleteCount)),
                                         geometry: geometry),
                        context: context, policy: policy)
        autocorrect?.noteShown(context, proposal: proposal)
        showNewAppChipIfNeeded()
        return true
    }

    /// What the finder makes of a word, leaving out words dismissed in the field.
    private func autoFixFinding(_ finder: CorrectionFinder, field: FieldID) -> (String) -> CorrectionFinding? {
        let dismissed = dismissedCorrections?.field == field ? (dismissedCorrections?.words ?? []) : []
        let waits = autocorrect?.waitsForReread
        return { stem in
            let found = CorrectionGate.sparing(finder.finding(before: stem, deferAmbiguous: true), dismissed: dismissed)
            return waits.map { CorrectionGate.leavingForReread(found, waits: $0) } ?? found
        }
    }

    /// Scores continuations of `head` on the suggestion model, framed like a suggestion for the same
    /// field. nil when the engine isn't the local model or the model isn't loaded right now.
    private func scoreContinuations(_ context: TextContext, head: String, continuations: [String],
                                    policy: AppPolicy) async -> [Float]? {
        // Strength Light and Efficiency power mode never use the model: no scoring, no load.
        guard correctionMode(policy).usesModel,
              let scorer = engine(policy) as? any ContinuationScoring else { return nil }
        var headContext = context
        headContext.before = head
        // The newest id: the scorer's job queues behind work already sent, and nothing newer is sent
        // while autocorrect is busy.
        var request = makeRequest(id: session.newestRequestID, context: headContext, policy: policy)
        // Only the field's own text: the screen and the clipboard often hold the same typo (a chat
        // about it, the line being copied), and the model would copy it from there.
        request.input.screenContext = nil
        request.input.clipboard = nil
        let scores = try? await scorer.scoreContinuations(request, continuations: continuations)
        // No model loaded (released while idle) and no suggestion request to reload it: autocorrect
        // reloads it itself, so the next choice in this field has the model again.
        if scores == nil, correctionMode(policy).usesModel, !(settings().enabled && policy.enabled) {
            prewarmedField = nil
            prewarmIfNewField(context, policy: policy, autocorrectOnly: true)
        }
        return scores
    }
}
