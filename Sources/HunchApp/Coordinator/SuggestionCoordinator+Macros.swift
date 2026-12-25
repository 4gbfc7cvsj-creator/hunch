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

/// Emoji, macros, and the GIF and word pickers: ghosts that replace the typed trigger (`ReplacementGhost`),
/// drawn, picked from and accepted here.
extension SuggestionCoordinator {
    // MARK: Emoji

    private func emojiPreferences(_ s: EmojiSettings) -> EmojiPreferences {
        EmojiPreferences(skinTone: EmojiSkinTone(rawValue: s.skinTone) ?? .none, includeNeutral: s.includeNeutral,
                         gender: EmojiGender(rawValue: s.gender) ?? .neutral)
    }

    /// Shows an emoji ghost when the caret follows a trigger; true when emoji mode took the context.
    /// Emoticons and ":" search follow the app's or site's policy (base: the general emoji setting).
    func showEmojiIfTriggered(_ context: TextContext, geometry: CaretGeometry, policy: AppPolicy) -> Bool {
        let emojiSettings = settings().emoji
        guard policy.emoticonEmojiEnabled || policy.emojiSearchEnabled, settings().enabled, policy.enabled,
              !context.hasMarkedText, CodeSurfaceRules.replacementsAllowed(surface: context.metadata.surface),
              context.selectionLength == 0, geometry.quality >= .derived,
              !(dismissedEmojiBefore?.field == context.field && dismissedEmojiBefore?.before == context.before),
              let trigger = EmojiTrigger.detect(before: context.before, limit: MacroDetector.listLimit,
                                                preferences: emojiPreferences(emojiSettings),
                                                usage: learning?.emojiUsage ?? [:]),
              trigger.kind.isAllowed(emoticons: policy.emoticonEmojiEnabled, search: policy.emojiSearchEnabled),
              let first = trigger.candidates.first
        else {
            clearEmoji()
            return false
        }
        // The model's ghost (and any request in flight) gives way to the emoji; an accept hold from
        // the previous suggestion must not switch the accept tap off under it.
        send(.escape(pauseBriefly: false))
        holdReleaser?.cancel()
        holdReleaser = nil
        func ghost(_ match: EmojiMatch) -> ReplacementGhost {
            ReplacementGhost(field: context.field, app: context.app, urlHost: context.urlHost,
                             before: context.before, deleteCount: trigger.triggerText.count,
                             replacement: match.emoji, display: match.emoji, struckText: nil, geometry: geometry)
        }
        // `:` search lists its matches (emoticons keep their single ghost).
        var pick: PickList?
        if case .shortcode = trigger.kind {
            let matches = Array(trigger.candidates.prefix(MacroDetector.listLimit))
            // Emoji rows are the emoji and its shortcode only (the name repeats it; the user, 2026-12-05).
            pick = makePickList(rows: matches.map { PickRow(icon: $0.emoji, title: ":\($0.shortcode ?? $0.name):",
                                                             detail: "") },
                                ghosts: matches.map(ghost), context: context)
        }
        showReplacement(pick?.ghosts[pick?.selected ?? 0] ?? ghost(first), context: context, policy: policy, pick: pick)
        return true
    }

    /// A pick list for these rows, or nil where it doesn't show (one row; an app or site with its own
    /// list). The same text again keeps the highlighted row (a re-read must not move it back).
    private func makePickList(rows: [PickRow], ghosts: [ReplacementGhost], context: TextContext) -> PickList? {
        guard PickListRules.showsList(rows: rows.count), rows.count == ghosts.count,
              !PickListRules.appShowsOwnList(bundleID: context.app.bundleID, urlHost: context.urlHost)
        else { return nil }
        var pick = PickList(rows: rows, ghosts: ghosts, caretAtLineEnd: context.caretAtLineEnd)
        if let current = pickList, let shown = emojiGhost, shown.field == context.field, shown.before == context.before,
           current.rows.indices.contains(current.selected),
           let same = rows.firstIndex(of: current.rows[current.selected]) {
            pick.selected = same
        }
        return pick
    }

    /// Shows a macro's ghost when the caret follows a trigger and a query with a result (Settings →
    /// Macros); true when it took the context. Works with the general Suggestions switch off, but not where
    /// Hunch is off for the app or site (`MacroGate`). Shells and spreadsheet formulas only get Ask (their `/` and `=` belong to the command line or the formula).
    func showMacroIfTriggered(_ context: TextContext, geometry: CaretGeometry, policy: AppPolicy) -> Bool {
        // This app's or category's own kinds and triggers (Apps & Sites → Macros) over Settings → Macros.
        var macroSettings = settings().macros.effective(kinds: policy.macroKinds, triggers: policy.macroTriggers)
        macroSettings.enabled = MacroGate.allows(settings: settings(), policy: policy)
        // Only on-Mac models where the app is local only (the user, 2026-12-04; job 61 S2).
        let localOnly = LocalOnly.isOn(policy)
        let models = PromptModel.usable(settings().directPrompts, localOnly: localOnly)
        var commands = macroSettings.commands.filter { !localOnly || !$0.isOnline }
        let shell = context.metadata.surface == .shell
            || !CodeSurfaceRules.replacementsAllowed(surface: context.metadata.surface)
        if shell || SpreadsheetFormula.isFormula(in: context) {
            for kind in MacroKind.allCases where kind != .ask { macroSettings.setTrigger("", for: kind) }
            commands = []
        }
        // Allowed with Tab just now: the saved setting may not have come back yet. Once it has, the saved
        // answer rules: switching the lookup off and on again in Settings (back to "ask") asks again.
        if settings().macros.currencyAllowed != nil { currencyAllowedNow = false }
        if currencyAllowedNow, macroSettings.currencyAllowed == nil { macroSettings.currencyAllowed = true }
        // Online lookups never where the app is local only (map links are built here and stay on);
        // each is off once the user said not now (the detector skips those).
        if localOnly {
            macroSettings.gifsAllowed = false
            macroSettings.synonymsAllowed = false
            macroSettings.currencyAllowed = false
        }
        let environment = MacroEnvironment(clipboard: { NSPasteboard.general.string(forType: .string) },
                                           hasScreen: screen?.excerptText(for: context.field, policy: policy)?.isEmpty == false,
                                           currencyRates: macroSettings.currencyAllowed == true ? currencyRates.rates : nil)
        guard macroSettings.enabled, !context.hasMarkedText, context.selectionLength == 0,
              geometry.quality >= .derived,
              !(dismissedEmojiBefore?.field == context.field && dismissedEmojiBefore?.before == context.before),
              case let matches = MacroDetector.candidates(before: context.before, settings: macroSettings,
                                                          models: models, commands: commands, environment: environment),
              let match = matches.first
        else {
            if gifSearch.isActive { gifSearch.reset() }
            if wordLookup.isActive { wordLookup.reset() }
            return false
        }
        // Currency: fetch rates when none are cached or they're a day old (only once allowed).
        if match.usesRates, macroSettings.currencyAllowed == true { currencyRates.refreshIfStale() }
        send(.escape(pauseBriefly: false))
        holdReleaser?.cancel()
        holdReleaser = nil
        if case .gifSearch(let query) = match.action {
            if wordLookup.isActive { wordLookup.reset() }
            showGIFSearch(query: query, typed: match.typed, context: context, geometry: geometry, policy: policy)
            return true
        }
        if gifSearch.isActive { gifSearch.reset() }
        if case .wordSearch(let relation, let word) = match.action {
            showWordLookup(word: word, relation: relation, typed: match.typed, context: context, geometry: geometry,
                           policy: policy)
            return true
        }
        if wordLookup.isActive { wordLookup.reset() }
        let ghosts = matches.map { macroGhost($0, context: context, geometry: geometry, policy: policy) }
        let pick = makePickList(rows: matches.map { PickRow(title: $0.title, detail: $0.detail) }, ghosts: ghosts,
                                context: context)
        Self.perf("macro kind=\(match.kind.rawValue)\(pick.map { " list=\($0.rows.count)" } ?? "")")
        showReplacement(pick?.ghosts[pick?.selected ?? 0] ?? ghosts[0], context: context, policy: policy, pick: pick)
        return true
    }

    // MARK: GIF search

    private func showGIFSearch(query: String, typed: String, context: TextContext, geometry: CaretGeometry,
                               policy: AppPolicy) {
        gifSearch.update(query: query, field: context.field)
        var ghost = ReplacementGhost(field: context.field, app: context.app, urlHost: context.urlHost,
                                     before: context.before, deleteCount: typed.count, replacement: "",
                                     display: gifSearch.ghostText, struckText: nil, geometry: geometry)
        ghost.isGIF = true
        Self.perf("macro kind=online")
        drawGIF(ghost, caretAtLineEnd: context.caretAtLineEnd, policy: policy)
    }

    /// `/syn happy`: the word list under the caret (the GIF picker's panel); Tab puts the word in.
    private func showWordLookup(word: String, relation: MacroMatch.WordRelation, typed: String, context: TextContext,
                                geometry: CaretGeometry, policy: AppPolicy) {
        wordLookup.update(word: word, relation: relation, field: context.field)
        var ghost = ReplacementGhost(field: context.field, app: context.app, urlHost: context.urlHost,
                                     before: context.before, deleteCount: typed.count, replacement: "",
                                     display: wordLookup.ghostText, struckText: nil, geometry: geometry)
        ghost.isWords = true
        Self.perf("macro kind=online words")
        drawGIF(ghost, caretAtLineEnd: context.caretAtLineEnd, policy: policy)
    }

    /// The grid or word list under the caret, with the ghost (GIF search and word lookups alike).
    private func drawGIF(_ ghost: ReplacementGhost, caretAtLineEnd: Bool, policy: AppPolicy) {
        drawReplacement(ghost, caretAtLineEnd: caretAtLineEnd, policy: policy, pick: nil)
        let caret = ghost.geometry.caretRect
        let panel = ghost.isWords ? wordLookup.panel : gifSearch.panel
        panel.show(ghost.isWords ? wordLookup.gridState : gifSearch.gridState,
                   topLeft: CGPoint(x: caret.minX, y: caret.minY - 6), caretTop: caret.maxY)
    }

    /// Results or previews arrived: redraw the grid and the ghost's words, if the search still shows.
    func redrawGIF() {
        if var ghost = emojiGhost, ghost.isWords, wordLookup.field == ghost.field {
            ghost.display = wordLookup.ghostText
            emojiGhost = ghost
            let caretAtLineEnd = latestContext?.context.field == ghost.field
                ? latestContext?.context.caretAtLineEnd ?? true : true
            drawGIF(ghost, caretAtLineEnd: caretAtLineEnd, policy: policy(bundleID: ghost.app.bundleID,
                                                                          urlHost: ghost.urlHost))
            return
        }
        guard var ghost = emojiGhost, ghost.isGIF, gifSearch.field == ghost.field else { return }
        ghost.display = gifSearch.ghostText
        let caretAtLineEnd = latestContext?.context.field == ghost.field ? latestContext?.context.caretAtLineEnd ?? true : true
        drawGIF(ghost, caretAtLineEnd: caretAtLineEnd, policy: policy(bundleID: ghost.app.bundleID, urlHost: ghost.urlHost))
    }

    /// An arrow on the GIF grid.
    func movePick(_ step: PickStep) {
        if emojiGhost?.isWords == true, wordLookup.isActive {
            wordLookup.move(step)
            redrawGIF()
            return
        }
        guard emojiGhost?.isGIF == true, gifSearch.isActive else { return }
        gifSearch.move(step)
        redrawGIF()
    }

    /// A click on a GIF (or word) in the grid: highlight it and insert it, as Tab would.
    func pickGIF(at index: Int) {
        if let ghost = emojiGhost, ghost.isWords, wordLookup.selectOnPage(index) {
            acceptWords(ghost)
            return
        }
        guard let ghost = emojiGhost, ghost.isGIF, gifSearch.selectOnPage(index) else { return }
        acceptGIF(ghost)
    }

    /// Tab on a word list: allow (first use), or put the picked word in place of `/syn word`.
    func acceptWords(_ ghost: ReplacementGhost) {
        if wordLookup.phase == .consent {
            onLookupConsent?(.synonyms, true)
            wordLookup.allow()
            redrawGIF()
            return
        }
        guard let word = wordLookup.selectedWord else { return }
        clearEmoji()
        guard latestBefore?.field == ghost.field, latestBefore?.before == ghost.before else { return }
        let policy = policy(bundleID: ghost.app.bundleID, urlHost: ghost.urlHost)
        let inserter = self.inserter
        insertReplacement {
            if case .failed(let reason) = await inserter.replace(deletingBackward: ghost.deleteCount, with: word,
                                                                  into: ghost.app, mode: policy.insertion,
                                                                  chunkSize: policy.injectionChunkSize ?? 16,
                                                                  workarounds: policy.insertionWorkarounds) {
                Self.perf("word insert failed: \(reason)")
            }
        }
    }

    /// Tab on an online lookup's first-use question (currency): allowed from now on; the rates are
    /// fetched and the macro shows again with its result.
    func acceptLookupConsent(_ lookup: OnlineLookup, ghost: ReplacementGhost) {
        onLookupConsent?(lookup, true)
        if lookup == .currency {
            currencyAllowedNow = true
            currencyRates.refreshIfStale()
        }
        rerunWaitingMacro(force: true)
    }

    /// Rates arrived (or the question was answered): the macro before the caret shows again, if a
    /// currency ghost still waits in the field the latest read is from.
    func rerunWaitingMacro(force: Bool = false) {
        guard let ghost = emojiGhost, force || ghost.waitsForRates || ghost.lookupConsent != nil,
              let (context, _) = latestContext, context.field == ghost.field,
              let placed = latestPlacedGeometry, placed.field == context.field else { return }
        let policy = policy(bundleID: context.app.bundleID, urlHost: context.urlHost)
        if !showMacroIfTriggered(context, geometry: placed.geometry, policy: policy) { clearEmoji() }
    }

    /// Tab on GIF search: allow (first use), or put the picked GIF in place of `/gif query`. Tab
    /// while results load does nothing.
    func acceptGIF(_ ghost: ReplacementGhost) {
        if gifSearch.phase == .consent {
            onGIFConsent?(true)
            gifSearch.allow()
            redrawGIF()
            return
        }
        guard let result = gifSearch.selectedResult else { return }
        let query = gifSearch.query
        clearEmoji()
        guard latestBefore?.field == ghost.field, latestBefore?.before == ghost.before else { return }
        let policy = policy(bundleID: ghost.app.bundleID, urlHost: ghost.urlHost)
        Task { await insertGIF(result, query: query, ghost: ghost, policy: policy) }
    }

    /// Image apps get the GIF file pasted (the user's clipboard comes back after); everywhere else,
    /// and when the download fails, its link is typed.
    private func insertGIF(_ result: GIFResult, query: String, ghost: ReplacementGhost, policy: AppPolicy) async {
        let inserter = self.inserter
        if GIFInsertRules.pastesImage(bundleID: ghost.app.bundleID) {
            if let file = await GIFSearchController.file(for: result, query: query) {
                // The download took a moment: the field must still end in what was typed.
                guard latestBefore?.field == ghost.field, latestBefore?.before == ghost.before else {
                    Self.perf("gif insert: field changed during download")
                    return
                }
                let outcome = await inserter.replaceHoldingClipboard(
                    deletingBackward: ghost.deleteCount,
                    withPasteboard: GIFInsertRules.pasteboardEntries(fileURL: file.url, data: file.data),
                    into: ghost.app, holder: .macro)
                if case .failed(let reason) = outcome {
                    Self.perf("gif insert: paste failed: \(reason)")
                    inserter.releaseClipboard(restore: true, holder: .macro)
                    NSSound.beep()
                    return
                }
                // An image can't be seen in a text read: give the app time to take it, then put the clipboard back.
                try? await Task.sleep(for: .milliseconds(1500))
                inserter.releaseClipboard(restore: true, holder: .macro)
                return
            }
            Self.perf("gif insert: download failed, typing the link")
            guard latestBefore?.field == ghost.field, latestBefore?.before == ghost.before else { return }
        }
        let link = result.gifURL.absoluteString
        let mode: InsertionMode = policy.insertion
        if case .failed(let reason) = await inserter.replace(deletingBackward: ghost.deleteCount, with: link,
                                                              into: ghost.app, mode: mode,
                                                              chunkSize: policy.injectionChunkSize ?? 16,
                                                              workarounds: policy.insertionWorkarounds) {
            Self.perf("gif insert: link failed: \(reason)")
        }
    }

    /// The ghost for one macro result.
    private func macroGhost(_ match: MacroMatch, context: TextContext, geometry: CaretGeometry,
                            policy: AppPolicy) -> ReplacementGhost {
        var ghost = ReplacementGhost(field: context.field, app: context.app, urlHost: context.urlHost,
                                     before: context.before, deleteCount: 0, replacement: "",
                                     display: match.display, struckText: nil, geometry: geometry)
        ghost.isMacro = true
        switch match.action {
        case .insert(let text, let caretBack):
            ghost = ReplacementGhost(field: context.field, app: context.app, urlHost: context.urlHost,
                                     before: context.before, deleteCount: match.typed.count, replacement: text,
                                     display: match.display, struckText: nil, geometry: geometry)
            ghost.isMacro = true
            ghost.caretBack = caretBack
        case .ask(let model, let prompt):
            ghost.directPrompt = DirectPromptAsk(model: model, prompt: prompt, span: match.typed, context: context,
                                                 geometry: geometry, policy: policy)
        case .command(let command, let input, let span):
            let model = PromptModel(id: command.id, name: command.label, source: command.source, command: "")
            // Latest cached screen read for this field (nil when screen awareness is off or blocked).
            let screenText = command.readsScreen ? screen?.excerptText(for: context.field, policy: policy) : nil
            ghost.directPrompt = DirectPromptAsk(model: model, prompt: command.prompt(for: input, screen: screenText),
                                                 span: span,
                                                 context: context, geometry: geometry, policy: policy,
                                                 cancelSpan: match.typed, direct: !command.review)
        case .gifSearch, .wordSearch:
            break   // showGIFSearch and showWordLookup draw their own ghosts
        case .allowLookup(let lookup):
            ghost.lookupConsent = lookup
        case .waitForRates:
            ghost.waitsForRates = true
            if currencyRates.isUnavailable { ghost.display = "  exchange rates unavailable (offline?)" }
        }
        return ghost
    }

    // MARK: Replacement ghosts

    func showReplacement(_ ghost: ReplacementGhost, context: TextContext, policy: AppPolicy,
                         pick: PickList? = nil) {
        drawReplacement(ghost, caretAtLineEnd: context.caretAtLineEnd, policy: policy, pick: pick)
    }

    func drawReplacement(_ ghost: ReplacementGhost, caretAtLineEnd: Bool, policy: AppPolicy,
                         pick: PickList?) {
        heldBackHint = nil   // drawn over by the replacement
        emojiGhost = ghost
        pickList = pick
        if let pick {
            let caret = ghost.geometry.caretRect
            pickListPanel.show(rows: pick.rows, selected: pick.selected,
                               topLeft: CGPoint(x: caret.minX, y: caret.minY - 6), caretTop: caret.maxY)
        } else {
            pickListPanel.hide()
        }
        dismissStyleTag()
        // Corrections draw over the host's word, so they need the inline position.
        var mode: GhostMode = ghost.struckText != nil ? .inline
            : chooseMode(ghost.geometry, field: ghost.field, caretAtLineEnd: caretAtLineEnd, policy: policy)
        let measured = mode == .mirror
            ? TextCalibrator.key(bundleID: ghost.app.bundleID, geometry: ghost.geometry).flatMap(calibrator.calibration(for:))
            : nil
        let mirror = mode == .mirror ? mirrorContent(field: ghost.field, geometry: ghost.geometry, measured: measured) : nil
        if mode == .mirror, mirror == nil { mode = .card }
        mirrorShown = mode == .mirror
        presenter.present(GhostPresentation(text: ghost.display, geometry: ghost.geometry, mode: mode,
                                            measuredBaseline: measured?.baselineAboveCaretBottom,
                                            struckText: ghost.struckText, tweaks: GhostTweaks(policy), mirror: mirror))
        publishEmoji(policy: policy)
        keyboard.setAcceptTapEnabled(true)
        if emojiRepublisher == nil {
            emojiRepublisher = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: Self.republishInterval)
                    guard !Task.isCancelled, let self, let emoji = self.emojiGhost else { return }
                    self.publishEmoji(policy: self.policy(bundleID: emoji.app.bundleID, urlHost: emoji.urlHost))
                }
            }
        }
    }

    func publishEmoji(policy: AppPolicy) {
        guard let emoji = emojiGhost else { return }
        var snapshot = ArbiterSnapshot(field: emoji.field, hasGhost: true, publishedAt: mach_absolute_time(),
                                       tabAllowed: tabAllowed, alternativesAvailable: false,
                                       wordKey: policy.acceptWordKey, fullKey: policy.acceptFullKey)
        // The grid takes Return and the arrows only while it has something to pick: on the first-use
        // question, while loading, or with nothing found, they belong to the app (Return sends the message),
        // and only Tab answers the question (a habitual Return must not send the query online).
        let gridPicking = (emoji.isGIF && gifSearch.isActive && gifSearch.phase == .results)
            || (emoji.isWords && wordLookup.isActive && wordLookup.phase == .results)
        snapshot.pickerActive = pickList != nil || gridPicking
        if gridPicking { snapshot.pickerColumns = GIFGridPanel.columns }
        arbiter.publish(snapshot)
    }

    func clearEmoji() {
        guard emojiGhost != nil else { return }
        emojiGhost = nil
        pickList = nil
        pickListPanel.hide()
        if gifSearch.isActive { gifSearch.reset() }
        if wordLookup.isActive { wordLookup.reset() }
        emojiRepublisher?.cancel()
        emojiRepublisher = nil
        presenter.hide()
        arbiter.publish(nil)
        keyboard.setAcceptTapEnabled(false)
    }

    func acceptEmoji(_ ghost: ReplacementGhost) {
        if ghost.isGIF {
            acceptGIF(ghost)
            return
        }
        if ghost.isWords {
            acceptWords(ghost)
            return
        }
        if let lookup = ghost.lookupConsent {
            acceptLookupConsent(lookup, ghost: ghost)
            return
        }
        if ghost.waitsForRates { return }   // nothing to put in yet
        clearEmoji()
        if let ask = ghost.directPrompt {
            guard latestBefore?.field == ghost.field, latestBefore?.before == ghost.before else { return }
            onDirectPrompt?(ask)
            return
        }
        // A fix (not an emoji) was taken: a small signal against learning that word.
        if ghost.struckText != nil, let word = correctionSkips.accepted() { learning?.noteCorrectionAccepted(word) }
        if ghost.struckText != nil { autocorrect?.noteAccepted() }
        // The field must still hold exactly what the ghost was built from; a lagging read would
        // otherwise make the Backspaces delete the wrong characters.
        guard latestBefore?.field == ghost.field, latestBefore?.before == ghost.before else { return }
        let policy = policy(bundleID: ghost.app.bundleID, urlHost: ghost.urlHost)
        let inserter = self.inserter
        // A fix taken with Tab can be put back later (not an emoji). Recorded before it goes in, so
        // the reads showing it already find it (a lagging read still showing the word is ignored).
        if ghost.struckText != nil {
            autocorrect?.noteTabFix(field: ghost.field, before: ghost.before, deleteCount: ghost.deleteCount,
                                    replacement: ghost.replacement)
        }
        // A macro's text with line breaks is pasted: typed, a line break would be Return (sending a
        // chat message).
        let mode: InsertionMode = ghost.isMacro && ghost.replacement.contains(where: \.isNewline)
            ? .paste : policy.insertion
        let caretBack = ghost.caretBack
        let app = ghost.app
        if ghost.isMacro, mode == .paste || mode == .pasteMatchStyle {
            insertReplacement { await self.pasteMacro(ghost, mode: mode, policy: policy) }
            return
        }
        insertReplacement {
            _ = await inserter.replace(deletingBackward: ghost.deleteCount, with: ghost.replacement, into: ghost.app,
                                       mode: mode, chunkSize: policy.injectionChunkSize ?? 16,
                                       workarounds: policy.insertionWorkarounds)
            // A snippet's {cursor}: Left arrow back to it.
            for _ in 0..<caretBack {
                guard inserter.pressKey(UInt16(kVK_LeftArrow), into: app) else { break }
            }
        }
    }

    /// Longest wait for a read showing one step of a pasted macro.
    static let macroStepWait: Duration = .seconds(2)

    /// A macro pasted in steps, each after a read shows the one before landed: the Backspaces, then
    /// the paste (the clipboard holds the text until the read shows it in), then the arrow keys back
    /// to `{cursor}`. Posted all at once, some hosts (Messages) ran the paste after the arrows, or
    /// after the clipboard was put back. A step never seen in time is logged and the next one goes
    /// ahead anyway (the old timing, later).
    private func pasteMacro(_ ghost: ReplacementGhost, mode: InsertionMode, policy: AppPolicy) async {
        let inserter = self.inserter, app = ghost.app
        let cut = latestContext?.context.field == ghost.field && latestContext?.context.beforeIsCut == true
        if ghost.deleteCount > 0 {
            let posted = ContinuousClock.now
            if case .failed(let reason) = await inserter.replace(deletingBackward: ghost.deleteCount, with: "",
                                                                  into: app, mode: mode, chunkSize: 16) {
                Self.perf("macro paste: deletes failed: \(reason)")
                return
            }
            let cleared = MacroInsertCheck.expectedBefore(ghost.before, deleteCount: ghost.deleteCount)
            if await awaitMacroRead(of: ghost.field, since: posted, shows: cleared, cut: cut) == false {
                Self.perf("macro paste: deletes not seen in the field (pasting anyway)")
            }
        }
        // The wait above can take up to two seconds: if the focus moved to another field meanwhile, the
        // snippet must not land there (the trigger in the first field is already gone; nothing is pasted).
        if let now = latestContext?.context, now.field != ghost.field {
            Self.perf("macro paste: focus moved to another field, not pasted")
            NSSound.beep()
            return
        }
        let pasted = ContinuousClock.now
        let outcome = await inserter.insertHoldingClipboard(ghost.replacement, into: app, mode: mode,
                                                            chunkSize: policy.injectionChunkSize ?? 16,
                                                            workarounds: policy.insertionWorkarounds, holder: .macro)
        if case .failed(let reason) = outcome {
            Self.perf("macro paste: insert failed: \(reason)")
            inserter.releaseClipboard(restore: true, holder: .macro)
            // The trigger and query are already gone: type them back rather than leave nothing.
            if ghost.deleteCount > 0 {
                let typed = String(ghost.before.suffix(ghost.deleteCount))
                if case .failed(let why) = await inserter.replace(deletingBackward: 0, with: typed, into: app,
                                                                   mode: .unicodeEvents, chunkSize: 16) {
                    Self.perf("macro paste: putting the trigger back failed: \(why)")
                }
            }
            NSSound.beep()
            return
        }
        let full = MacroInsertCheck.expectedBefore(ghost.before, deleteCount: ghost.deleteCount,
                                                   inserted: ghost.replacement)
        let landed = await awaitMacroRead(of: ghost.field, since: pasted, shows: full, cut: cut)
        if !landed { Self.perf("macro paste: text not seen in the field") }
        // Put back now: the read showed the paste (or the wait ran out, well past any host seen).
        inserter.releaseClipboard(restore: true, holder: .macro)
        // Arrow keys only once the paste is seen: a paste still pending would land after them, and
        // in a field read differently they would move the caret somewhere unknown.
        guard landed else {
            if ghost.caretBack > 0 { Self.perf("macro paste: {cursor} skipped (paste not confirmed)") }
            return
        }
        for _ in 0..<ghost.caretBack {
            guard inserter.pressKey(UInt16(kVK_LeftArrow), into: app) else { break }
        }
    }

    /// Asks for reads every 30 ms until one of `field` taken after `since` shows `expected` before the
    /// caret; false after `macroStepWait`.
    private func awaitMacroRead(of field: FieldID, since: ContinuousClock.Instant, shows expected: String,
                                cut: Bool) async -> Bool {
        let deadline = ContinuousClock.now + Self.macroStepWait
        while ContinuousClock.now < deadline {
            if let latest = latestContext?.context, latest.capturedAt >= since, latest.field == field,
               MacroInsertCheck.shows(expected, readBefore: latest.before, readIsCut: cut || latest.beforeIsCut) {
                return true
            }
            requestContextNow()
            try? await Task.sleep(for: .milliseconds(30))
        }
        return false
    }
}
