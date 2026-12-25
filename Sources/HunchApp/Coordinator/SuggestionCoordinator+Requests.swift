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

/// Prewarm and suggestion requests: building them, starting them, and the results coming back.
extension SuggestionCoordinator {
    // MARK: Prewarm

    /// On focusing a new field, prefill its prompt in the background (no decoding), so the first
    /// suggestion, which often waits for the minimum word count, starts from a warm cache and a
    /// model released while idle reloads early. Uses the current request id, so the session's
    /// next real request (a higher id) supersedes it.
    /// `autocorrectOnly`: suggestions are off and autocorrect needs the model (its choices score on
    /// it, `scoreContinuations`); the prompt then holds only the field's own text, like a scoring
    /// request, and no suggestion follows.
    func prewarmIfNewField(_ context: TextContext, policy: AppPolicy, autocorrectOnly: Bool = false) {
        let policy = Self.requestPolicy(policy, context: context)
        guard prewarmedField != context.field, autocorrectOnly || settings().enabled, !context.hasMarkedText,
              let engine = engine(policy) else { return }
        prewarmedField = context.field
        var request = makeRequest(id: session.latestRequestID, context: context, policy: policy)
        request.prewarmOnly = true
        if autocorrectOnly {
            request.input.screenContext = nil
            request.input.clipboard = nil
        }
        Task { await engine.prewarm(request) }
    }

    /// The cached exchange rates for a voice macro, when currency lookups are allowed (nil otherwise or
    /// before the first fetch; a stale cache is refreshed for next time).
    func voiceMacroRates(_ macros: MacroSettings) -> CurrencyRates? {
        guard macros.currencyAllowed == true else { return nil }
        currencyRates.refreshIfStale()
        return currencyRates.rates
    }

    // MARK: Requests

    /// Shell commands always use the on-device model: shell history and terminal text never go to
    /// an endpoint, whatever the app or global engine choice.
    static func requestPolicy(_ policy: AppPolicy, context: TextContext) -> AppPolicy {
        guard context.metadata.surface == .shell else { return policy }
        var local = policy
        local.engineOverride = .local
        return local
    }

    /// Whole milliseconds from `start` to now.
    nonisolated static func ms(since start: ContinuousClock.Instant) -> Int {
        Int((ContinuousClock.now - start) / .milliseconds(1))
    }

    /// One counts-only line in perf.log while debug logging is on.
    nonisolated static func perf(_ line: String) {
        guard PromptDebugLog.isEnabled else { return }
        PromptDebugLog.note(line, file: "perf.log")
    }

    nonisolated static func perfResult(_ result: CompletionResult, displayed: Bool, late: Bool = false) {
        guard PromptDebugLog.isEnabled else { return }
        let fate: String = switch result.outcome {
        case .show: displayed ? "shown" : "not-displayed"
        case .suppress(let reason): "suppressed:\(reason.rawValue)"
        }
        func ms(_ d: Duration?) -> String {
            d.map { String(format: "%.1f", Double($0.components.seconds) * 1000 + Double($0.components.attoseconds) / 1e15) } ?? "-"
        }
        perf("result id=\(result.id.raw) fate=\(fate)\(late ? " late=1" : "") path=\(result.path.rawValue) firstMs=\(ms(result.timings.firstVisible)) "
             + "totalMs=\(ms(result.timings.total)) syncMs=\(ms(result.timings.promptSync)) "
             + "decodedPrompt=\(result.timings.decodedPromptTokens)"
             + (result.dynamic.map { " " + $0.logFields } ?? ""))
    }

    func startRequest(id: RequestID, context: TextContext) {
        Self.perf("request id=\(id.raw) keyMs=\(lastKeyDown.map { String(Self.ms(since: $0)) } ?? "-")")
        // One still waiting out the pause is cancelled before any GPU work; one already at the model
        // keeps running (the engine aborts it at its next decode step if it can) for a late result.
        if let task = inflight, let atModel = inflightAtModel {
            lateRequests[atModel.raw] = task
        } else {
            inflight?.cancel()
        }
        inflight = nil
        inflightAtModel = nil
        let policy = Self.requestPolicy(policy(bundleID: context.app.bundleID, urlHost: context.urlHost), context: context)
        guard settings().enabled, let engine = engine(policy) else { return }
        engine.cancel(olderThan: id)
        if context.metadata.surface == .shell {
            startShellRequest(id: id, context: context, policy: policy, engine: engine)
            return
        }
        var request = makeRequest(id: id, context: context, policy: policy)
        request.streamsCheckedPartials = settings().showWhileWriting
        let learning = self.learning
        let delay = requestDelay
        // The user's own chat shorthand in a casual conversation (`ShorthandSwap`); needs learning here,
        // since it comes from what they typed.
        let swapsShorthand = shorthandSwaps(policy: policy, context: context)
        // The suggestion starts inside the word being typed: that word is the user's, never swapped.
        let continuesWord = ResultShaping.continuesWord(before: context.before)
        inflight = Task { [weak self] in
            do {
                // A new keystroke within the pause cancels this task before any GPU work starts.
                if delay > .zero { try await Task.sleep(for: delay) }
                // Learned words only where learning is allowed, so a private name learned in one
                // app doesn't surface in another the user has excluded.
                if let learning {
                    let appKey = AppKey.make(bundleID: context.app.bundleID, urlHost: context.urlHost)
                    let learningAllowed = CodeSurfaceRules.learningAllowed(policy: policy, surface: context.metadata.surface)
                    let conversation = learning.conversation(for: context)
                    async let bias = learning.bias(for: context.before, appKey: appKey, conversation: conversation,
                                                  learningAllowed: learningAllowed)
                    async let style = learning.styleExamples(for: context.before, field: context.field,
                                                             appKey: appKey, learningAllowed: learningAllowed)
                    // Gated learned-word notes, from the same screen text the prompt gets (instruct
                    // framers name them; the document framer for base models ignores them).
                    let screen = request.input.screenContext
                    async let vocabulary = learning.vocabulary(for: context.before, screen: screen,
                                                               appKey: appKey, conversation: conversation,
                                                               learningAllowed: learningAllowed)
                    request.bias = await bias
                    request.input.styleExamples = await style
                    let notes = await vocabulary
                    request.input.vocabulary = notes.words
                    request.learnedNotes = notes.diagnostics
                }
                let shorthand = swapsShorthand ? await learning?.shorthandProfile() ?? .empty : .empty
                try Task.checkCancellation()
                self?.inflightAtModel = id
                defer { self?.requestEnded(id) }
                self?.streams[id.raw] = (.now, nil, nil)
                // With streaming off the engine still reports the raw text as it is decoded; showing
                // it would flash suggestions the finished result then changes or hides (e.g. one
                // below the confidence floor), so only checked partials reach the session.
                let streamsPartials = request.streamsCheckedPartials
                let result = try await engine.complete(request) { [weak self] text in
                    guard streamsPartials else { return }
                    // A phrase that may still grow into a swapped one is held back until it's finished.
                    let shown = ShorthandSwap.apply(text, profile: shorthand, continuesWord: continuesWord,
                                                    partial: true).text
                    guard !shown.isEmpty else { return }
                    Task { @MainActor in self?.streamed(id: id, text: shown, context: context) }
                }
                guard !Task.isCancelled, let self else {
                    Self.perf("superseded id=\(id.raw)")
                    DiagnosticNotes.judge(id, .notDisplayed("the result came back after you had typed on, so it was dropped"))
                    return
                }
                let shown: String? = if case .show(let text) = result.outcome { text } else { nil }
                let shaped = ResultShaping.finalText(shown, profile: shorthand, continuesWord: continuesWord)
                let text = shaped.text
                if !shaped.swaps.isEmpty {
                    Self.perf("shorthand id=\(id.raw) swaps=\(shaped.swaps.count) cap=\(shorthand.cap) "
                              + "qualifying=\(shorthand.forms.count)")
                }
                let late = id != self.session.latestRequestID
                self.send(.result(id: result.id, text: text, requestContext: context))
                if case .suppress(.lowConfidence) = result.outcome, !late {
                    self.showHeldBackHint(for: context, shortfall: result.heldBack?.shortfall)
                }
                // A late result shows only the part not typed yet, so compare the ghost's end.
                let displayed = ResultShaping.displayed(text, ghostRemaining: self.session.visibleGhost?.remaining)
                Self.perfResult(result, displayed: displayed, late: late)
                DiagnosticNotes.judge(id, text: text, displayed: displayed, late: late,
                                      shown: self.session.visibleGhost?.remaining)
                if displayed, let fit = self.presenter.lastFit,
                   let remaining = self.session.visibleGhost?.remaining,
                   fit.text == remaining.replacingOccurrences(of: "\n", with: " ") {
                    DiagnosticNotes.cutAtEdge(id, drawn: fit.drawn, of: fit.text)
                    if result.dynamic != nil {
                        let words = { (s: String) in s.split(whereSeparator: \.isWhitespace).count }
                        Self.perf("draw-fit id=\(id.raw) words=\(words(fit.text)) drawnWords=\(words(fit.drawn)) "
                                  + "chars=\(fit.text.count) drawnChars=\(fit.drawn.count)")
                    }
                }
                self.perfStream(id: id, final: text)
                if let text, displayed {
                    self.showNewAppChipIfNeeded()
                    self.hints.showStyleKeysIfNeeded(on: self.session.visibleGhost)
                    learning?.noteShown(context: context, text: text, scores: result.wordScores)
                    self.outcomes.noteShown(context: context, text: text, result: result, late: late)
                }
            } catch {
                // Cancellation and engine errors simply produce no suggestion.
                Self.perf("ended id=\(id.raw) without a result (\(error is CancellationError ? "cancelled" : "error"))")
            }
        }
    }

    /// Checked words of a suggestion still being written.
    private func streamed(id: RequestID, text: String, context: TextContext) {
        send(.partial(id: id, text: text, requestContext: context))
        guard session.visibleGhost?.remaining == text, var stream = streams[id.raw] else { return }
        if stream.first == nil { stream.first = .now - stream.start }
        stream.last = text
        streams[id.raw] = stream
    }

    /// One counts-only line per request whose stream was shown: what the final result did to it.
    private func perfStream(id: RequestID, final: String?) {
        guard let stream = streams.removeValue(forKey: id.raw), let last = stream.last, let first = stream.first
        else { return }
        let outcome = switch final {
        case nil: "vanished"
        case last?: "kept"
        case let text? where text.hasPrefix(last): "grew"
        case let text? where last.hasPrefix(text): "shortened"
        default: "changed"
        }
        let ms = Double(first.components.seconds) * 1000 + Double(first.components.attoseconds) / 1e15
        Self.perf("stream id=\(id.raw) outcome=\(outcome) firstMs=\(String(format: "%.1f", ms))")
    }

    private func requestEnded(_ id: RequestID) {
        streams[id.raw] = nil
        lateRequests[id.raw] = nil
        if inflightAtModel == id { inflightAtModel = nil }
    }

    /// At a shell prompt: the newest matching command from the user's history, shown at once; else
    /// the local model writes the rest of the line, shown only when it names real commands, parses,
    /// and is not risky (`ShellEnvironment.isValidSuggestion`). Nothing is learned here.
    private func startShellRequest(id: RequestID, context: TextContext, policy: AppPolicy,
                                   engine: any CompletionEngine) {
        let typed = context.metadata.typedCommand ?? ""
        let historyFile = shellHistory
        let environment = shellEnvironment
        let delay = requestDelay
        let request = makeRequest(id: id, context: context, policy: policy)
        inflight = Task { [weak self] in
            do {
                let history = await Task.detached { historyFile.current() }.value
                if let fromHistory = history.completion(for: typed) {
                    guard !Task.isCancelled, let self else { return }
                    self.send(.result(id: id, text: fromHistory, requestContext: context))
                    return
                }
                if delay > .zero { try await Task.sleep(for: delay) }
                let result = try await engine.complete(request) { _ in }
                guard !Task.isCancelled else { return }
                var text: String? = if case .show(let text) = result.outcome { text } else { nil }
                if let candidate = text {
                    let valid = await Task.detached { environment.isValidSuggestion(typed + candidate) }.value
                    if !valid {
                        text = nil
                        DiagnosticNotes.judge(id, .blockedByShellCheck)
                    }
                }
                guard !Task.isCancelled, let self else { return }
                self.send(.result(id: result.id, text: text, requestContext: context))
            } catch {
                // Cancellation and engine errors simply produce no suggestion.
            }
        }
    }

    /// How many recent history commands the model sees.
    static let shellRecentCommands = 8

    /// The note the model gets at a shell prompt: one command line, and the user's recent commands.
    static func shellInstructions(recent: [String]) -> String {
        var note = "Complete the command line typed at this shell prompt with one valid shell command. "
            + "Write only the command, never prose or an explanation."
        if !recent.isEmpty {
            note += "\nCommands I ran recently:\n" + recent.map { "  " + $0 }.joined(separator: "\n")
        }
        return note
    }

    func makeRequest(id: RequestID, context: TextContext, policy: AppPolicy) -> CompletionRequest {
        if context.metadata.surface == .shell { return makeShellRequest(id: id, context: context) }
        // The rules live in HunchCore (`SuggestionRequestBuilder`), shared with the eval; this passes the
        // live state they need.
        // Latest cached excerpt for this field only; a request never waits for OCR.
        let excerpt = screen?.excerptText(for: context.field, policy: policy)
        let tone = threadToneReading(for: context, screen: excerpt)
        let environment = RequestEnvironment(
            screenContext: excerpt,
            screenInterfaceDropped: screen?.excerptInterfaceDropped(for: context.field, policy: policy) ?? 0,
            clipboard: clipboard?.excerpt(for: context, policy: policy),
            preferredLanguages: InputMethodState.shared.promptLanguages,
            allowedScripts: InputSourceScripts.shared.allowed,
            preferredHanScript: InputSourceScripts.shared.preferredHan,
            fullUserName: NSFullUserName(), loginName: NSUserName(),
            style: style(for: context),
            roomCharacters: SuggestionRequestBuilder.usesDynamicLength(policy: policy, settings: settings())
                ? roomCharacters(for: context) : nil,
            threadTone: tone.reading.tone)
        var env = environment
        let form = officialForm(for: context, screen: excerpt)
        env.officialForm = form.isOfficial
        env.screenReadByAccessibility = screen?.excerptReadByAccessibility(for: context.field, policy: policy) ?? false
        var request = SuggestionRequestBuilder.make(id: id, context: context, policy: policy, settings: settings(),
                                                    environment: env)
        request.input.toneDiagnostic = toneDiagnostic(tone, context: context, policy: policy,
                                                      style: environment.style?.name)
        if form.isOfficial, let diagnostic = request.input.toneDiagnostic {
            let used = request.input.appInstructions?.contains(OfficialForm.instruction) == true
            request.input.toneDiagnostic = diagnostic + "\nOfficial form (\(form.signals.joined(separator: "; "))): "
                + (used ? "plain, neutral wording" : "found, but this place's own tone or a picked style is used")
        }
        shorthandTone = (context.field, tone.reading.tone, environment.style?.id)
        if let line = ShorthandGate.consoleLine(shorthandOutcome(policy: policy, field: context.field)),
           let diagnostic = request.input.toneDiagnostic {
            request.input.toneDiagnostic = diagnostic + "\n" + line
        }
        evalCapture.noteRequest(context, screen: request.input.screenContext,
                                screenOCR: screen?.alternateExcerptText(for: context.field, policy: policy))
        // Screen timing (perf.log only): how old the screen this request carries is, "none" when it
        // carries none though screen context is allowed here, "off" when it isn't.
        let screenNote: String
        if !screenOn(policy) || screen == nil { screenNote = "off" }
        else if request.input.screenContext == nil { screenNote = "none" }
        else if let age = screen?.excerptAge(for: context.field, policy: policy) {
            screenNote = String(Int(Double(age.components.seconds) * 1000 + Double(age.components.attoseconds) / 1e15))
        } else { screenNote = "none" }
        Self.perf("request-screen id=\(id.raw) app=\(context.urlHost ?? context.app.bundleID) "
                  + "chars=\(context.before.count) screenAgeMs=\(screenNote)"
                  + (request.input.screenReadByAccessibility ? " screenSource=ax" : "")
                  // Field key (pid + element, no generation) so field returns can be counted offline.
                  + " field=\(String(UInt32(truncatingIfNeeded: Int(context.field.pid) &* 1_000_003 &+ context.field.elementHash), radix: 16))"
                  + " gen=\(context.field.generation)"
                  + (request.decode.dynamicLength.map { " dynamicRoom=\($0.ceilingChars.map(String.init) ?? "none")"
                     + " dynamicFrom=\(policy.dynamicLength != nil ? "app" : "general")" } ?? ""))
        return request
    }

    /// Dynamic length's room for a request in `context`'s field: characters from the caret to the edge
    /// the inline ghost stops at, from the field's latest placed geometry. nil (no room limit, the
    /// 15-word ceiling still holds) when the caret's place is only estimated or belongs to another field.
    private func roomCharacters(for context: TextContext) -> Int? {
        guard let placed = latestPlacedGeometry, placed.field == context.field else {
            Self.perf("dynamic-room app=\(context.urlHost ?? context.app.bundleID) room=none why=no-geometry")
            return nil
        }
        let geometry = placed.geometry
        guard geometry.quality >= .derived else {
            Self.perf("dynamic-room app=\(context.urlHost ?? context.app.bundleID) room=none why=quality-\(geometry.quality)")
            return nil
        }
        let caret = geometry.caretRect
        let screens = NSScreen.screens
        guard let screen = OverlayLayout.screenIndex(for: caret, frames: screens.map(\.frame)).map({ screens[$0] })
                ?? NSScreen.main else {
            Self.perf("dynamic-room app=\(context.urlHost ?? context.app.bundleID) room=none why=no-screen")
            return nil
        }
        // The font the ghost would be drawn in here, so the room matches where drawing stops.
        let characterWidth = presenter.averageCharacterWidth(effectPresentation(" ", context: context, geometry: geometry))
        let room = OverlayLayout.roomCharacters(caretRect: caret, fieldFrame: geometry.fieldFrame,
                                                visibleFrame: screen.visibleFrame, characterWidth: characterWidth)
        if PromptDebugLog.isEnabled {
            let x = OverlayLayout.inlineX(caretRect: caret)
            let width = OverlayLayout.availableWidth(fromX: x, visibleFrame: screen.visibleFrame,
                                                     fieldFrame: geometry.fieldFrame, caretRect: caret)
            let edge = geometry.fieldFrame.map { OverlayLayout.caretInField(caret, field: $0) ? "field" : "screen(caret outside field)" } ?? "screen(no field frame)"
            Self.perf("dynamic-room app=\(context.urlHost ?? context.app.bundleID) room=\(room.map(String.init) ?? "none") "
                      + "quality=\(geometry.quality) caretX=\(Int(caret.minX)) caretH=\(String(format: "%.1f", caret.height)) "
                      + "fieldMaxX=\(geometry.fieldFrame.map { String(Int($0.maxX)) } ?? "-") width=\(Int(width)) edge=\(edge) "
                      + "font=\(geometry.font?.pointSize.map { String(format: "%.1f", $0) } ?? "-") "
                      + "charW=\(characterWidth.map { String(format: "%.2f", $0) } ?? "fallback-\(String(format: "%.2f", caret.height * OverlayLayout.averageCharacterWidthPerCaretHeight))")")
        }
        return room
    }

    /// A shell prompt's request: the screen lines and the prompt line as the text, one line out,
    /// none of the writer's prose settings (instructions, About me, screen OCR, clipboard).
    func makeShellRequest(id: RequestID, context: TextContext) -> CompletionRequest {
        var decode = settings().decode
        decode.wordStartMinFirstLogProb = settings().suggestionConfidence.wordStartMinFirstLogProb
        decode.maxWords = 24
        decode.minWords = 1
        decode.allowNewline = false
        let input = PromptInput(
            before: context.before, after: "", surface: .shell,
            // The history file is cached until it changes, so this rarely touches the disk.
            appInstructions: Self.shellInstructions(recent: shellHistory.current().recent(Self.shellRecentCommands)),
            preferredLanguages: Locale.preferredLanguages,
            maxWords: decode.maxWords, allowNewlines: false,
            appName: context.app.localizedName,
            quoteStyle: .straight)
        return CompletionRequest(id: id, context: context, input: input, decode: decode)
    }
}
