import AppKit
import HunchCore
import HunchEndpoint
import HunchEngine
import HunchHistory
import HunchInput
import HunchModels
import HunchOverlay
import HunchScreen

/// Suggested replies (Settings → General → Suggestions). When a field is empty and stays idle for
/// `suggestedRepliesDelayMs`, reads the screen fresh, asks the writing model for up to three replies
/// to the message waiting there, and shows them in a bubble above the caret. Tab highlights one,
/// Return or a click inserts it (nothing is sent), Escape closes the bubble, any other key closes it
/// and types as usual.
///
/// Nothing shows without screen text to reply to, or when the only model is a base model. Replies
/// leave this Mac only for a loopback endpoint (screen text never goes to a remote one). perf.log
/// gets counts and times only; the diagnostic console (while open) gets the prompt, the replies and
/// what became of the bubble.
@MainActor
final class SuggestedRepliesController {
    private let coordinator: SuggestionCoordinator
    private let router: EngineRouter
    private let models: ModelController
    private let screen: ScreenContextController?
    private let inserter: any TextInserting
    private let settings: () -> HunchSettings
    private let setReplyKeys: (_ shown: Bool, _ highlighted: Bool, _ arrows: ReplyArrows) -> Void
    private let bubble = SuggestedRepliesBubble()
    /// Learned replies (the user's usual answers to recurring questions); set by the app.
    var learning: LearningController?

    /// The empty field being watched, as last read.
    private var target: (context: TextContext, geometry: CaretGeometry, policy: AppPolicy)?
    private var timer: Task<Void, Never>?
    private var job: Task<Void, Never>?
    private var writer: (any WriteGenerating)?
    private var picker: ReplyPicker?
    /// Closed with Escape or answered: no more replies for this field until it has had text.
    private var doneField: FieldID?
    private var generation: UInt64 = 0
    /// Re-reads the screen while the field stays empty (`watchScreen`).
    private var watch: Task<Void, Never>?
    /// The screen text the shown (or last asked-for) replies answer.
    private var usedScreen: String?
    /// The request whose replies are being written (for the console's "what happened").
    private var asking: RequestID?
    /// The bubble on screen: its request, when it showed, Tabs pressed since, and where it showed
    /// (for the live log's `replies` line).
    private var shown: (id: RequestID, at: ContinuousClock.Instant, tabs: Int, context: TextContext?)?
    /// The screen check after a click outside the bubble (`noteMouseDown`).
    private var clickCheck: Task<Void, Never>?
    /// The last "not offered" reason logged, per field, so perf.log gets it once.
    private var loggedWait: (field: FieldID, why: String)?
    private var loggedWhyNot: (field: FieldID, why: String)?

    /// A fresher excerpt is fetched when the cached one is older than this.
    static let excerptMaxAge: Duration = .milliseconds(1500)
    static let excerptTimeout: Duration = .seconds(2)
    /// How often the screen is re-read while the field stays empty: quickly while replies are up (a new
    /// incoming message must not leave an old pair answering the wrong message), slowly otherwise.
    static let watchInterval: Duration = .seconds(4)
    static let watchIntervalShowing: Duration = .milliseconds(1200)
    /// Reads of an empty screen answered with another try (the box was just emptied, the screen not ready).
    static let emptyReadRetries = 3
    static let emptyReadRetryDelay: Duration = .milliseconds(1500)
    private var emptyReads = 0
    /// Replies hidden because the screen changed, kept until the next read says whether to ask again
    /// or the screen went back to what they answer.
    private var hiddenStale: (replies: [String], geometry: CaretGeometry, id: RequestID)?
    static let watchLimit: Duration = .seconds(180)

    init(coordinator: SuggestionCoordinator, router: EngineRouter, models: ModelController,
         screen: ScreenContextController?, inserter: any TextInserting, settings: @escaping () -> HunchSettings,
         setReplyKeys: @escaping (Bool, Bool, ReplyArrows) -> Void) {
        self.coordinator = coordinator
        self.router = router
        self.models = models
        self.screen = screen
        self.inserter = inserter
        self.settings = settings
        self.setReplyKeys = setReplyKeys
        bubble.onClick = { [weak self] index in self?.clicked(index) }
    }

    var isShowing: Bool { picker != nil }

    /// Dictation or voice conversation is running: the bubble closes and none is offered meanwhile,
    /// so it doesn't cover their ridge (the user's ask, 2026-12-19).
    private var voiceHolds = Set<String>()

    func holdForVoice(_ who: String, _ on: Bool) {
        guard on else {
            // The last one let go: a fresh read of the box, so replies are offered again if it is empty (an
            // unchanged field isn't reported by itself).
            if voiceHolds.remove(who) != nil, voiceHolds.isEmpty { coordinator.requestFreshReadNow() }
            return
        }
        let first = voiceHolds.isEmpty
        voiceHolds.insert(who)
        guard first else { return }
        end("voice started", "closed: dictation or voice conversation started")
        reset()
    }

    // MARK: Inputs (from the suggestion coordinator)

    /// A read of the focused field. `geometry` is where the caret is drawn (`effectGeometry`).
    func noteContext(_ context: TextContext, geometry: CaretGeometry, policy: AppPolicy, suggestionsOn: Bool) {
        guard voiceHolds.isEmpty else { return }
        if let current = target?.context.field, current != context.field {
            if current.pid == context.field.pid, current.elementHash == context.field.elementHash {
                Self.log("replies: same box, new field generation \(current.generation) → \(context.field.generation)")
            }
            doneField = nil
            emptyReads = 0
            end("focus moved", "closed: focus moved to another field")
            reset()
        }
        let s = settings()
        guard SuggestedRepliesGate.mayOffer(featureOn: s.suggestedRepliesEnabled, suggestionsOn: suggestionsOn,
                                            screenGlobally: s.screenContextEnabled, context: context, policy: policy) else {
            let why = SuggestedRepliesGate.whyNot(featureOn: s.suggestedRepliesEnabled, suggestionsOn: suggestionsOn,
                                                  screenGlobally: s.screenContextEnabled, context: context, policy: policy)
            // "Field has text" only on the box's first read (it changes with every key).
            let typed = why.hasPrefix("field has text")
            if loggedWhyNot?.field != context.field || (!typed && loggedWhyNot?.why != why) {
                loggedWhyNot = (context.field, why)
                Self.log("replies: not offered in \(context.app.bundleID) (\(why))")
            }
            // Text in the field: once it is empty again, replies may come back.
            if !SuggestedRepliesGate.isEmpty(context) {
                doneField = nil
                end("field got text", "closed: the field got text (typed, pasted or filled by the app)")
            } else {
                end("not allowed", "closed: replies are off or not allowed in this field now")
            }
            reset()
            target = nil
            return
        }
        target = (context, geometry, policy)
        // Same box, new frame: the app finished laying out after the bubble showed.
        if picker != nil {
            bubble.reposition(to: geometry)
            syncShownReplies()
        }
        guard doneField != context.field, picker == nil, job == nil, timer == nil, watch == nil else {
            let why = "done=\(doneField == context.field) showing=\(picker != nil) asking=\(job != nil) "
                + "timer=\(timer != nil) watching=\(watch != nil)"
            if loggedWait?.field != context.field || loggedWait?.why != why {
                loggedWait = (context.field, why)
                Self.log("replies: no new ask on this read (\(why))")
            }
            return
        }
        scheduleAsk(trigger: "first ask")
    }

    /// Asks after the idle delay (`suggestedRepliesDelayMs`) in the empty field.
    private func scheduleAsk(trigger: String) {
        let delayMs = HunchSettings.suggestedRepliesDelayMs
        let delay = Duration.milliseconds(max(0, delayMs))
        timer = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.voiceHolds.isEmpty else { return }
            self.timer = nil
            self.start(trigger: "\(trigger), after \(delayMs) ms idle in the empty field")
        }
    }

    /// How long after a click outside the bubble the screen is read again.
    static let clickCheckDelay: Duration = .milliseconds(500)

    /// A click anywhere (where the pointer is now). Outside the bubble it may have
    /// switched the conversation while the same box keeps focus (another chat in the sidebar): the
    /// screen is read again shortly after, and when it changed, the old replies close and new ones
    /// are asked for. When it didn't (a screenshot's drag, a click on nothing), they stay.
    func noteMouseDown() {
        guard picker != nil || job != nil, !bubble.contains(NSEvent.mouseLocation), let target, let screen else { return }
        let field = target.context.field, policy = target.policy
        clickCheck?.cancel()
        clickCheck = Task { [weak self] in
            try? await Task.sleep(for: Self.clickCheckDelay)
            guard !Task.isCancelled, let self, self.target?.context.field == field,
                  let text = await screen.freshExcerptText(for: field, policy: policy, maxAge: .zero,
                                                           timeout: Self.excerptTimeout),
                  !Task.isCancelled, self.target?.context.field == field, self.picker != nil || self.job != nil,
                  !SuggestedReplies.sameScreen(text, self.usedScreen) else { return }
            Self.log("replies: screen changed after a click, asking again")
            self.end("screen changed", "closed: you clicked elsewhere and the conversation on screen changed")
            self.reset()
            self.scheduleAsk(trigger: "re-ask: a click changed the conversation on screen")
        }
    }

    /// A key the bubble didn't take: it closes, the key reaches the app. A ⌘ shortcut leaves it open
    /// (a screenshot, switching tabs); one that changes the field (⌘V) closes it through the next read.
    func noteKeyDown(_ chord: KeyChord) {
        if chord.modifiers & ChordMatcher.command != 0 { return }
        end("closed by typing", "closed: you pressed a key the bubble doesn't take, so it went to the app")
        reset()
    }

    /// Focus moved away, was blocked, or Secure Input started.
    func focusEnded() {
        end("focus left", "closed: focus left the field (or it was blocked, or Secure Input started)")
        reset()
        target = nil
        doneField = nil
        emptyReads = 0
    }

    /// A key the bubble took (from the keyboard monitor).
    func handle(_ key: ReplyKey) {
        guard var picker else { return setReplyKeys(false, false, []) }
        switch key {
        case .next, .step:
            if case .step(let forward) = key { picker.step(forward: forward) } else { picker.next() }
            shown?.tabs += 1
            self.picker = picker
            bubble.setHighlight(picker.highlighted)
            // The highlighted chip grows, so the chips may wrap differently: the arrows follow.
            let a = bubble.arrangement
            setReplyKeys(true, picker.highlighted != nil,
                         ReplyArrows(rawValue: (a.stacked ? ReplyArrows.vertical.rawValue : 0)
                                     | (a.sideBySide ? ReplyArrows.horizontal.rawValue : 0)))
        case .insert:
            guard let text = picker.chosen, let index = picker.highlighted else { return }
            insert(text, index: index, how: "Return")
        case .dismiss:
            end("closed with Esc", "closed with Escape")
            doneField = target?.context.field
            reset()
        }
    }

    // MARK: Replies

    /// Asks for replies to the screen as it is now (`screenText`: a read just taken by the watch).
    /// A bubble already showing stays until the new replies replace it.
    /// `trigger` says why it asks, for the console.
    private func start(screenText: String? = nil, trigger: String) {
        guard let target, voiceHolds.isEmpty else { return }
        let field = target.context.field
        guard let writer = pickWriter(target.policy) else {
            Self.log("replies: no instruct model")
            return
        }
        self.writer = writer
        generation &+= 1
        let number = generation
        let id = RequestID(UInt64(number))
        asking = id
        let s = settings()
        let length = target.policy.length ?? s.length
        let screenTokens = HunchSettings.suggestedRepliesScreenTokens
        let started = ContinuousClock.now
        job = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.generation == number {
                    self.job = nil
                    self.watchScreen()
                }
            }
            let read: ScreenContextController.FreshRead?
            if let screenText {
                read = .init(text: screenText, fetched: true, age: .zero, waited: .zero)
            } else {
                read = await self.screen?.freshExcerpt(for: field, policy: target.policy,
                                                       maxAge: Self.excerptMaxAge, timeout: Self.excerptTimeout)
            }
            // Cancelled meanwhile (a key, a focus change, dictation started): no retry either.
            guard !Task.isCancelled, self.generation == number else { return }
            guard let read, !read.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                Self.log("replies: no screen text")
                if self.asking == id { self.asking = nil }
                // The box was just emptied or the screen wasn't ready: try again shortly.
                if self.emptyReads < Self.emptyReadRetries, self.timer == nil, self.target?.context.field == field {
                    self.emptyReads += 1
                    self.timer = Task { [weak self] in
                        try? await Task.sleep(for: Self.emptyReadRetryDelay)
                        guard !Task.isCancelled, let self else { return }
                        self.timer = nil
                        self.start(trigger: "retry \(self.emptyReads) after no screen text")
                    }
                }
                return
            }
            let text = read.text
            guard !Task.isCancelled, self.generation == number, self.target?.context.field == field else { return }
            self.usedScreen = text
            self.emptyReads = 0
            // The newest message is mine: nobody waits for a reply. The watch asks once someone answers.
            if ReplyQuestion.newestIsMine(screen: text) {
                Self.log("replies: newest message is mine, none offered")
                self.asking = nil
                self.end("replaced", "closed: the newest message on screen is yours")
                self.hideBubble()
                Self.noteFate(id, .replies(summary: "no bubble", detail: "no bubble: the newest message on screen is yours"))
                return
            }
            // The other side is still going (an AI's activity line, "is typing…"): wait. The watch asks again
            // once the screen changes.
            if ReplyGate.otherSideInProgress(text) {
                Self.log("replies: the other side is still going, none offered")
                self.asking = nil
                self.end("replaced", "closed: the other side is still writing or working")
                self.hideBubble()
                Self.noteFate(id, .replies(summary: "no bubble", detail: "no bubble: the other side is still writing or working"))
                return
            }
            let learned = await self.learning?.learnedReplies(context: target.context, screen: text)
            guard !Task.isCancelled, self.generation == number, self.target?.context.field == field else { return }
            let learnedLine = Self.describeLearned(learned)
            // A clear habit: the user's usual answers, without asking the model.
            if let suggestion = learned?.suggestion, suggestion.skipModel, let now = self.target {
                self.asking = nil
                let total = SuggestionCoordinator.ms(since: started)
                Self.log("replies: \(suggestion.replies.count) learned in \(total) ms, model not asked")
                Self.noteLearnedOnly(id, context: target.context, items: [
                    .init("Why it asked", trigger),
                    .init("Learned replies", learnedLine),
                    .init("To the bubble", "\(total) ms from asking"),
                ])
                let sampled = await Self.withBackdrop(now.geometry, pid: field.pid)
                // The sample takes 50-300 ms: the window may have moved or the field changed meanwhile.
                guard !Task.isCancelled, self.generation == number,
                      let geometry = self.currentGeometry(for: field, keeping: sampled) else { return }
                self.end("replaced", "replaced: the screen changed and new replies took its place")
                self.show(suggestion.replies, at: geometry, id: id)
                return
            }
            let learnedReplies = learned?.suggestion?.replies ?? []
            // Their newest message only closes the exchange ("ok thanks!"): nothing to answer, and the model
            // isn't asked. The writer's own habit for it (learned) still shows.
            if learnedReplies.isEmpty, ReplyGuard.finishedExchange(text) {
                Self.log("replies: their newest message closes the exchange, none offered")
                self.asking = nil
                self.end("replaced", "closed: the exchange on screen is finished")
                self.hideBubble()
                Self.noteFate(id, .replies(summary: "no bubble", detail: "no bubble: their newest message closes the exchange"))
                return
            }
            var input = await self.coordinator.writeInput(context: target.context, textBefore: "", textAfter: "")
            input.screenContext = text
            input.screenTokenLimit = screenTokens
            // Chinese replies follow the writer's input method, never the thread's script.
            input.preferredHanScript = InputSourceScripts.shared.replyHan()
            var request = WriteRequest(id: id, mode: .write, source: "", shape: .message, context: input)
            request.replies = ReplyRequest(length: length)
            request.replies?.learned = learnedReplies
            let modelStarted = ContinuousClock.now
            do {
                // Ask first whether anything waits for a reply (`ReplyGate`, job 57), and with `ReplyKind` on (the
                // default), in the same question what kind of message it is: its instructions join the prompt.
                // The yes/no question decides whether anything waits (stricter, back in front since 2026-12-22, the
                // user); only then the kind question picks instructions, and its "nothing" can still close it.
                var gateChance: Double?
                if ReplyGate.enabled, learnedReplies.isEmpty, let local = writer as? LocalWriter {
                    gateChance = try await local.replyWaitingChance(screen: text)
                    if ReplyKind.enabled, (gateChance ?? 1) >= ReplyGate.floor,
                       let kindChances = try await local.replyKindChances(screen: text) {
                        request.replies?.kind = ReplyKind.sure(kindChances)
                        let shares = ReplyKind.allCases.map { "\($0.letter)\(Int(((kindChances[$0] ?? 0) * 100).rounded()))" }
                        Self.log("replies: kind \(request.replies?.kind?.rawValue ?? "unsure") (\(shares.joined(separator: " ")))")
                        gateChance = min(gateChance ?? 1, ReplyKind.waitingChance(kindChances))
                    }
                }
                if let chance = gateChance {
                    guard !Task.isCancelled, self.generation == number, self.target?.context.field == field else { return }
                    if chance < ReplyGate.floor {
                        self.asking = nil
                        let model = SuggestionCoordinator.ms(since: modelStarted)
                        Self.log("replies: gate \(Int((chance * 100).rounded()))% < \(Int((ReplyGate.floor * 100).rounded()))%, "
                                 + "no bubble (\(model) ms)")
                        self.end("replaced", "closed: nothing on screen seemed to wait for a reply")
                        self.hideBubble()
                        Self.noteFate(id, .replies(summary: "no bubble",
                                                   detail: "no bubble: the model said nothing waits for a reply "
                                                       + "(\(Int((chance * 100).rounded()))% yes)"))
                        return
                    }
                }
                let raw = try await writer.write(request) { _ in }
                guard !Task.isCancelled, self.generation == number, let now = self.target,
                      now.context.field == field else { return }
                self.asking = nil
                let parsed = SuggestedReplies.parse(raw, labels: SpeakerLabel.labels(inScreen: text))
                // A weak last reply (the model nearly stopped before it, or was much less sure of it).
                let (scored, dropped) = ReplyScoring.keep(parsed, scores: (writer as? LocalWriter)?.lastReplyScores ?? [])
                // Never the model talking about its task, or a reply that repeats their message.
                // The last message Hunch saw sent is the app's, maybe from another chat: only when it's on screen.
                let onScreen = AXChatScreen.matchKey(text)
                let sent = (self.screen?.sentMessages(for: now.context).suffix(1) ?? []).filter {
                    onScreen.contains(AXChatScreen.matchKey($0))
                }
                let mine = ReplyGuard.myNewestLine(text) + sent
                let (modelReplies, guarded) = ReplyGuard.filter(scored, screen: text, mine: mine,
                                                                kind: request.replies?.kind)
                if !guarded.isEmpty { Self.log("replies: \(guarded.count) dropped (task talk, or repeats a message)") }
                let replies = SuggestedReplies.merge(learned: learnedReplies, model: modelReplies)
                let total = SuggestionCoordinator.ms(since: started)
                let model = SuggestionCoordinator.ms(since: modelStarted)
                let screenMs = Int(read.waited / .milliseconds(1)), age = Int(read.age / .milliseconds(1))
                Self.log("replies: \(replies.count)\(dropped == nil ? "" : " (1 dropped)") in \(total) ms (screen \(screenMs) ms "
                         + "\(read.fetched ? "fresh" : "cached"), age \(age) ms, \(text.count) chars; model \(model) ms)"
                         + (screenText == nil ? "" : " re-ask"))
                Self.noteBubble(id, [
                    .init("Why it asked", trigger),
                    .init("Screen read", "\(read.fetched ? "read now" : "recent read reused"), \(age) ms old, "
                          + "\(screenMs) ms waited, \(text.count) characters before the token limit"),
                    .init("Your sent messages", read.sent.map { s in
                        "\(s.remembered) remembered for this app; \(s.confirmed) matched on screen (labeled Me), "
                            + "\(s.vetoed) Me label\(s.vetoed == 1 ? "" : "s") taken off below them"
                    } ?? "not checked (re-ask with the screen already read)"),
                    .init("Learned replies", learnedLine),
                    .init("Model", "\(model) ms (waiting for the model, reading the prompt and writing)"),
                    .init("To the bubble", "\(total) ms from asking"
                          + (screenText == nil ? " (plus the \(HunchSettings.suggestedRepliesDelayMs) ms idle wait)" : "")),
                    .init("Dropped", dropped.map { "reply \(parsed.count), \"\($0.reply)\" (\(ReplyScoring.describe($0))): "
                        + "the model nearly stopped before it or was much less sure of it" } ?? "nothing"),
                ])
                if replies.isEmpty {
                    self.end("replaced", "closed: the screen changed and nothing new awaited a reply")
                    self.hideBubble()
                    Self.noteFate(id, .replies(summary: "no bubble",
                                               detail: "no bubble: the model found nothing waiting for a reply"))
                } else {
                    let sampled = await Self.withBackdrop(now.geometry, pid: field.pid)
                    guard !Task.isCancelled, self.generation == number,
                          let geometry = self.currentGeometry(for: field, keeping: sampled) else { return }
                    self.end("replaced", "replaced: the screen changed and new replies took its place")
                    self.show(replies, at: geometry, id: id)
                }
            } catch {
                // Cancelled by a key, a focus change or a re-ask: `end` already noted why.
                guard !Task.isCancelled, self.generation == number else { return }
                if self.asking == id { self.asking = nil }
                Self.log("replies: failed (\(type(of: error)))")
                Self.noteFate(id, .replies(summary: "failed", detail: "failed: \(type(of: error))"))
            }
        }
    }

    /// While the field stays empty, re-reads the screen every `watchInterval` (for `watchLimit`) and
    /// asks again once the conversation changed and then held still for one more read (a reply that
    /// is still streaming in is waited out). Text recognition varies a little from read to read, so
    /// "changed" means the newest words differ, not any character (`SuggestedReplies.sameScreen`).
    private func watchScreen() {
        guard watch == nil, let target, doneField != target.context.field, let screen else { return }
        let field = target.context.field, policy = target.policy
        watch = Task { [weak self] in
            var pending: String?
            let until = ContinuousClock.now + Self.watchLimit
            while ContinuousClock.now < until {
                let showing = self?.picker != nil || self?.hiddenStale != nil
                try? await Task.sleep(for: showing ? Self.watchIntervalShowing : Self.watchInterval)
                guard !Task.isCancelled, let self, self.target?.context.field == field else { return }
                guard let text = await screen.freshExcerptText(for: field, policy: policy, maxAge: .zero,
                                                               timeout: Self.excerptTimeout),
                      !Task.isCancelled else { continue }
                if SuggestedReplies.sameScreen(text, self.usedScreen) {
                    pending = nil
                    // A one-read blip that hid the replies: they answer this screen again.
                    if let stale = self.hiddenStale, self.picker == nil, let now = self.target {
                        self.hiddenStale = nil
                        // Sample the box fill again (the chips lose it otherwise), then use the newest position.
                        let sampled = await Self.withBackdrop(now.geometry, pid: field.pid)
                        if !Task.isCancelled, self.picker == nil, self.target?.context.field == field,
                           let geometry = self.currentGeometry(for: field, keeping: sampled) {
                            self.show(stale.replies, at: geometry, id: stale.id)
                        }
                    }
                    continue
                }
                // The conversation moved on: the shown pair answers an older message, so hide it now
                // (unless the user is moving its highlight); new ones come once the screen holds still.
                if self.picker != nil, self.picker?.highlighted == nil, let now = self.target {
                    let replies = self.picker?.replies ?? []
                    if let id = self.shown?.id {
                        self.hiddenStale = (replies, now.geometry, id)
                        self.end("replaced", "hidden: the screen changed, so these answer an older message")
                        self.hideBubble()
                        Self.log("replies: screen changed, old replies hidden")
                    }
                }
                let similarity = self.usedScreen.map { SuggestedReplies.screenSimilarity(text, $0) } ?? 0
                guard let earlier = pending, SuggestedReplies.sameScreen(text, earlier) else {
                    pending = text
                    continue
                }
                // Don't swap the replies under a highlight the user is moving.
                if self.picker?.highlighted != nil { continue }
                let score = String(format: "%.2f", similarity)
                Self.log("replies: screen changed (similarity \(score)), asking again")
                self.watch = nil
                self.hiddenStale = nil
                self.start(screenText: text, trigger: "re-ask: the screen changed (newest words \(score) alike, "
                           + "below 0.75) and held still for one more read")
                return
            }
            self?.watch = nil
        }
    }

    /// The box's own fill read off the screen when the app reports neither its text nor background
    /// color (the new Discord's empty box), so the chips match a dark box in a light system.
    static func withBackdrop(_ geometry: CaretGeometry, pid: pid_t) async -> CaretGeometry {
        guard geometry.font?.textColor == nil, geometry.font?.backgroundColor == nil,
              let frame = geometry.fieldFrame,
              let fill = await FieldBackdrop.sample(pid: pid, field: frame, ownPid: ProcessInfo.processInfo.processIdentifier)
        else { return geometry }
        var out = geometry
        var font = out.font ?? FontHint()
        font.backgroundColor = fill
        out.font = font
        log("replies: box color read from screen (lum \(String(format: "%.2f", fill.luminance)))")
        return out
    }

    /// The target's newest geometry for `field`, with the box fill from an earlier sample
    /// (`sampled`, which was taken from older geometry). Nil when the field is no longer the target.
    private func currentGeometry(for field: FieldID, keeping sampled: CaretGeometry) -> CaretGeometry? {
        guard let now = target, now.context.field == field else { return nil }
        var out = now.geometry
        if out.font?.backgroundColor == nil, out.font?.textColor == nil, let fill = sampled.font?.backgroundColor {
            var font = out.font ?? FontHint()
            font.backgroundColor = fill
            out.font = font
        }
        return out
    }

    private func show(_ replies: [String], at geometry: CaretGeometry, id: RequestID) {
        let picker = ReplyPicker(replies: replies)
        self.picker = picker
        shown = (id, ContinuousClock.now, 0, target?.context)
        Self.noteFate(id, .replies(summary: "shown \(replies.count)", detail: "\(replies.count) shown, still open"))
        // The replies pop in like suggestions: this app's own look, else Appearance.
        let s = settings()
        bubble.effectLook = s.effectsForQuickReplies
            ? target.flatMap { GhostTweaks($0.policy).appearance } ?? s.appearance : nil
        bubble.show(replies, highlighted: nil, geometry: geometry, layout: s.suggestedRepliesLayout)
        syncShownReplies()
        setReplyKeys(true, false, [])
    }

    /// Inline, replies that don't fit on the caret's line are left out of the bubble: Tab, the arrows
    /// and Return must only reach the ones on screen.
    private func syncShownReplies() {
        guard var picker, bubble.isVisible, bubble.shownCount < picker.replies.count else { return }
        let all = picker.replies.count
        picker.keepFirst(bubble.shownCount)
        self.picker = picker
        Self.log("replies: \(bubble.shownCount) of \(all) fit on the line inline")
    }

    private func clicked(_ index: Int) {
        guard let picker, picker.replies.indices.contains(index) else { return }
        insert(picker.replies[index], index: index, how: "a click")
    }

    private func insert(_ text: String, index: Int, how: String) {
        if let shown {
            let tabs = shown.tabs == 1 ? "1 Tab" : "\(shown.tabs) Tabs"
            end("inserted #\(index + 1)", "inserted reply \(index + 1) of \(picker?.replies.count ?? 0) with \(how) "
                + "after \(tabs)")
        }
        guard let target else { return reset() }
        doneField = target.context.field
        learning?.notePicked(text, field: target.context.field)
        reset()
        let policy = target.policy, app = target.context.app
        let inserter = self.inserter
        coordinator.keylessText.noteOwnInsert()  // a click is no key press
        Self.log("replies: inserting #\(index + 1) len=\(text.count)")
        Task {
            let outcome = await inserter.insert(text, into: app, mode: policy.insertion,
                                                chunkSize: policy.injectionChunkSize ?? 16,
                                                workarounds: policy.insertionWorkarounds)
            if case .failed = outcome { Self.log("replies: insert failed") }
        }
    }

    /// Notes what became of the bubble on screen (or the replies being written), once: perf.log
    /// gets `summary` and how long it was up, the console's record the full `detail`.
    private func end(_ summary: String, _ detail: String) {
        if let shown {
            self.shown = nil
            let up = String(format: "%.1f s", Double((ContinuousClock.now - shown.at) / .milliseconds(100)) / 10)
            let tabs = summary.hasPrefix("inserted") ? "" : ", \(shown.tabs) Tab\(shown.tabs == 1 ? "" : "s")"
            Self.log("replies: \(summary) after \(up)\(tabs)")
            Self.noteFate(shown.id, .replies(summary: summary, detail: "\(detail), \(up) after it showed\(tabs)"))
            if let context = shown.context, let replies = picker?.replies {
                coordinator.noteRepliesOutcome(context: context, replies: replies, result: summary,
                                               tabs: shown.tabs, visible: ContinuousClock.now - shown.at)
            }
        }
        if let asking, summary != "replaced" {
            self.asking = nil
            Self.log("replies: cancelled before ready (\(summary))")
            Self.noteFate(asking, .replies(summary: "cancelled", detail: "cancelled before the replies were ready: \(detail)"))
        }
    }

    /// Hides the bubble and stops any timer or generation.
    private func reset() {
        end("closed", "closed")
        clickCheck?.cancel()
        timer?.cancel()
        timer = nil
        if job != nil {
            job?.cancel()
            job = nil
            writer?.cancelWrites()
        }
        watch?.cancel()
        watch = nil
        hiddenStale = nil
        usedScreen = nil
        generation &+= 1
        hideBubble()
    }

    private func hideBubble() {
        if picker != nil {
            picker = nil
            bubble.hide()
        }
        setReplyKeys(false, false, [])
    }

    // MARK: Model

    /// The model that writes replies: the writing source's loopback endpoint when chosen and
    /// answering, else its local model. Nil when that model is a base model or missing.
    private func pickWriter(_ policy: AppPolicy) -> (any WriteGenerating)? {
        let s = models.settings
        let use: ModelUse = s.useWritingModel ? .writing : .autocomplete
        let config = s.useWritingModel ? s.writeEndpoint : s.endpoint
        if LocalOnly.endpointAllowed(policy), let endpoint = router.slot(use).available,
           let config, EndpointURLPolicy.isLoopback(config.baseURL) {
            return endpoint
        }
        if !s.useWritingModel || models.writingModelIsLanguageModel {
            guard !models.languageModelIsBase else { return nil }
            let coordinator = self.coordinator
            let id = coordinator.currentRequestID
            return models.languageModelWriter(currentID: { id })
        }
        return models.instructWriter()
    }

    /// Why replies can't show with these settings, for Settings; nil when they can.
    func blockedReason(_ s: HunchSettings) -> String? {
        if !s.screenContextEnabled {
            return "Screen awareness is off, so quick replies show only in apps and sites whose screen context is set to "
                + "On (Apps & Sites): they need to see the message you're replying to."
        }
        if s.useWritingModel {
            return models.instructEntry() == nil ? "Needs an instruct writing model (Settings → Models)." : nil
        }
        return models.languageModelIsBase
            ? "Needs an instruct model: the Language Model is a base model. Turn on a separate writing model in Settings → Models."
            : nil
    }

    private static func log(_ line: String) { SuggestionCoordinator.perf(line) }

    /// The console's "what happened" for request `id` (no-op while the console is closed).
    private static func noteFate(_ id: RequestID, _ fate: DiagnosticFate) {
        guard DiagnosticRecorder.shared.isEnabled else { return }
        DiagnosticRecorder.shared.update(requestKey: id.raw, kind: .suggestedReplies) { $0.fate = fate }
    }

    /// What learned replies found for the message, for the console.
    static func describeLearned(_ learned: (keys: [String], suggestion: LearnedSuggestion?)?) -> String {
        guard let learned else {
            return "not used: off (needs Learn words and phrases), not allowed in this app, or no message of theirs "
                + "is the newest on screen"
        }
        let asked = learned.keys.map { "\"\(String($0.prefix(80)))\"" }.joined(separator: " / ")
        guard let s = learned.suggestion else { return "nothing learned yet for their question \(asked)" }
        let list = s.replies.map { "\"\($0)\"" }.joined(separator: ", ")
        let how = s.skipModel ? "a clear habit, so the model was not asked"
            : "not a clear habit yet (needs \(LearnedReplies.casesToSkip)+ sends, \(Int(LearnedReplies.coverageToSkip * 100))% "
                + "covered), so they go first and the model was told about them"
        return "\(list) for \(asked) (\(String(format: "%.2f", s.similarity)) alike; \(s.cases) send\(s.cases == 1 ? "" : "s"), "
            + "\(Int((s.coverage * 100).rounded()))% covered): \(how)"
    }

    /// Starts a console record for replies shown without the model (there is no prompt to record).
    private static func noteLearnedOnly(_ id: RequestID, context: TextContext, items: [DiagnosticSection.Item]) {
        guard DiagnosticRecorder.shared.isEnabled else { return }
        _ = DiagnosticRecorder.shared.record(DiagnosticRecord(
            requestKey: id.raw, kind: .suggestedReplies, appName: context.app.localizedName, domain: context.urlHost,
            model: "learned replies (no model)", sections: [DiagnosticSection("Bubble", items)]))
    }

    /// Adds the "Bubble" section (why it asked, the screen read, timings) to request `id`'s record.
    private static func noteBubble(_ id: RequestID, _ items: [DiagnosticSection.Item]) {
        guard DiagnosticRecorder.shared.isEnabled else { return }
        DiagnosticRecorder.shared.update(requestKey: id.raw, kind: .suggestedReplies) { record in
            record.sections.insert(DiagnosticSection("Bubble", items), at: 0)
        }
    }
}

/// What the General pane shows under "Quick replies" when they can't work (set by the app).
@MainActor @Observable
final class SuggestedRepliesStatus {
    static let shared = SuggestedRepliesStatus()
    var blockedReason: String?
}
