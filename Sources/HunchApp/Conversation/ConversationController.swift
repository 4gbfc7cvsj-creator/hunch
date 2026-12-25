import AppKit
import Foundation
import HunchCore
import HunchInput
import HunchOverlay
import HunchPolicy

/// EXPERIMENTAL voice conversation mode (docs/features/voice-conversation.md). The shortcut turns it
/// on for the chat in front: each new reply is read aloud, the mic opens for the answer, the answer
/// is dictated into the box, then sent (after a read-back and "send it" with Confirm before send on;
/// else after a short pause unless the user says "wait"). The shortcut again, Esc, or saying "stop"
/// ends it. While a reply is read, the shortcut skips to the user's turn.
@MainActor
final class ConversationController {
    private let coordinator: SuggestionCoordinator
    private let dictation: DictationController
    private let inserter: UnicodeEventInserter
    private let settings: () -> HunchSettings
    private let speech = SpeechOutput()
    private let pill = DictationPill()
    /// The state line along the bottom of the chat's text box; the pill is only for problems and notes.
    private let glow = ConversationGlow()
    /// Keeps the line on the box's bottom edge while the window moves.
    private var glowFollow: Task<Void, Never>?
    private var hotKey: DictationHotKey?
    private(set) var shortcutRefused = false

    private struct Session {
        var app: AppIdentity
        var reader: ChatWindowReader
        /// Texts sent in this conversation (speaker evidence for apps without "You said" labels).
        var sent: [String] = []
    }
    private var session: Session?
    /// What was read of the chat, and whether the window still shows it.
    private var watch = ReplyWatch(baseline: [])
    private var loop: Task<Void, Never>?
    private enum Phase { case waiting, summarizing, reading, listening, sending }
    private var phase = Phase.waiting
    /// The reply just summarized, for "read it all".
    private var fullReply: String?
    /// The summary being made, and whether the dictation shortcut asked to skip it.
    private var summaryTask: Task<String?, Never>?
    private var skipReading = false
    /// The longest a summary may take before the whole reply is read instead.
    static let summaryTimeout: Duration = .seconds(8)
    /// With the answer ending on the dictation shortcut, a pause this long still ends it.
    static let shortcutModePause = 30.0
    /// Said in front of the waiting pill once (how the last turn ended).
    private var waitingNote: String?

    /// How often the chat is read while waiting for a reply.
    static let pollEvery: Duration = .milliseconds(500)
    /// After reading aloud, a moment before the mic opens (the speaker's tail).
    static let afterSpeech: Duration = .milliseconds(300)
    /// With Confirm before send off: how long "wait" can still stop the send.
    /// How long the mic waits for an answer to start before going back to waiting for a reply.
    static let answerTimeout = 10.0

    init(coordinator: SuggestionCoordinator, dictation: DictationController, inserter: UnicodeEventInserter,
         settings: @escaping () -> HunchSettings) {
        self.coordinator = coordinator
        self.dictation = dictation
        self.inserter = inserter
        self.settings = settings
        hotKey = DictationHotKey(onPress: { [weak self] in self?.pressed() })
        dictation.conversationPress = { [weak self] in
            guard let self, self.session != nil else { return false }
            switch self.phase {
            case .reading:
                self.speech.stop()
                return true
            case .summarizing:
                self.skipReading = true
                self.summaryTask?.cancel()
                return true
            case .waiting, .listening, .sending:
                return false
            }
        }
    }

    var isActive: Bool { session != nil }

    /// Settings changed: register the shortcut again, and end a conversation the user turned off.
    func apply(_ settings: HunchSettings) {
        let on = settings.conversation.enabled && settings.dictation.enabled
        let chord = on ? settings.conversation.shortcut : nil
        if let chord, settings.shortcutConflicts(for: \.conversation.shortcut).isEmpty {
            shortcutRefused = !(hotKey?.register(chord) ?? true)
        } else {
            // Unset, or another Hunch shortcut has the keys (Settings says which).
            _ = hotKey?.register(nil)
            shortcutRefused = false
        }
        if !on, isActive { end("Voice conversation off") }
    }

    // MARK: Shortcut

    private func pressed() {
        guard let _ = session else {
            begin()
            return
        }
        switch phase {
        case .reading:
            // Skip the rest of the reply: straight to the user's turn.
            speech.stop()
        case .waiting, .summarizing, .listening, .sending:
            end("Voice conversation ended")
        }
    }

    private func begin() {
        // A dictation is being spoken or put in: its box and mic are taken.
        guard !dictation.isBusy else {
            NSSound.beep()
            return
        }
        coordinator.requestContextNow()
        guard let front = NSWorkspace.shared.frontmostApplication, let bundleID = front.bundleIdentifier,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        guard SecureInputProbe.isSecureEventInputEnabled() == false else {
            show("Voice conversation is off in password fields", problem: true)
            return
        }
        guard coordinator.dictationPrivacy(frontmostBundleID: bundleID) != .refuse else {
            show("Dictation is off in this app", problem: true)
            return
        }
        let app = AppIdentity(bundleID: bundleID, pid: front.processIdentifier, localizedName: front.localizedName)
        session = Session(app: app, reader: ChatWindowReader(pid: app.pid, bundleID: app.bundleID,
                                                                     fieldHash: coordinator.latestContext?.context.field.elementHash))
        dictation.setConversationIndicator(true)
        coordinator.replies?.holdForVoice("conversation", true)
        dictation.conversationActivity = { [weak self] activity in
            switch activity {
            case .level(let level): self?.glow.setLevel(level)
            case .transcribing: self?.setGlow(.typing)
            }
        }
        glowFollow = Task { [weak self] in await self?.followBox() }
        loop = Task { [weak self] in await self?.run() }
    }

    private func setGlow(_ state: ConversationGlow.State) {
        glow.show(state, box: nil)
    }

    /// Reads the box's frame a few times a second and keeps the line on its bottom edge.
    private func followBox() async {
        while !Task.isCancelled, let reader = session?.reader {
            if let frame = await reader.boxFrame(), let screen = NSScreen.screens.first {
                // Accessibility is top-left based; windows are bottom-left based on the primary screen.
                let box = CGRect(x: frame.minX, y: screen.frame.height - frame.maxY, width: frame.width, height: frame.height)
                if glow.state == nil { glow.show(.waiting, box: box) } else { glow.follow(box: box) }
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
    }

    /// Hunch is quitting: `say` is its own process and would talk on.
    func appWillQuit() {
        loop?.cancel()
        speech.stop()
    }

    /// Ends the conversation (shortcut, "stop", Esc, or a problem).
    private func end(_ message: String, problem: Bool = false) {
        loop?.cancel()
        loop = nil
        session = nil
        phase = .waiting
        summaryTask?.cancel()
        summaryTask = nil
        glowFollow?.cancel()
        glowFollow = nil
        glow.hide()
        dictation.setConversationIndicator(false)
        coordinator.replies?.holdForVoice("conversation", false)
        dictation.conversationActivity = nil
        speech.stop()
        dictation.stopConversationListening()
        show(message, problem: problem)
    }

    private func show(_ text: String, problem: Bool = false, for seconds: Double = 2) {
        pill.show(.message(text, isProblem: problem), near: coordinator.latestContext?.geometry.caretRect)
        pill.hide(after: seconds)
    }

    // MARK: The loop

    private func run() async {
        guard let first = await session?.reader.read(sent: []) else {
            end("Can't read this window's messages", problem: true)
            return
        }
        // An empty chat is fine: the mode can start a conversation.
        watch = ReplyWatch(baseline: first.messages)
        SuggestionCoordinator.perf("conversation start app=\(session?.app.bundleID ?? "-") messages=\(first.messages.count)")
        // The user speaks first: the mic opens as soon as the mode is on (the user's ask, 2026-12-18),
        // with no spoken announcement (2026-12-19): the ridge turning red says it's listening.
        guard !Task.isCancelled, session != nil else { return }
        await answerTurn()
        while !Task.isCancelled, let current = session {
            phase = .waiting
            // Let the green "sent" flash show before the line goes back to waiting.
            if glow.state == .sent { try? await Task.sleep(for: .milliseconds(700)) }
            setGlow(.waiting)
            if let note = waitingNote {
                show(note, for: 3)
                waitingNote = nil
            }
            try? await Task.sleep(for: Self.pollEvery)
            guard !Task.isCancelled else { return }
            // The user is dictating something themselves: nothing is read over the open mic; the reply waits.
            guard !dictation.isBusy else { continue }
            guard let read = await current.reader.read(sent: current.sent) else { continue }
            guard !Task.isCancelled, !dictation.isBusy else { continue }
            let now = ProcessInfo.processInfo.systemUptime
            guard let reply = watch.observe(read.messages, responding: read.responding, now: now) else { continue }
            SuggestionCoordinator.perf("conversation reply messages=\(reply.count) chars=\(reply.map(\.spoken.count).reduce(0, +))")
            // Read it aloud; the shortcut skips to the user's turn.
            let s = settings().conversation
            let full = reply.map(\.spoken).joined(separator: "\n")
            fullReply = nil
            var spoken = full
            skipReading = false
            if s.wantsSummary(full) {
                // The dictation shortcut here skips to the user's turn; the conversation shortcut ends the mode.
                phase = .summarizing
                setGlow(.summarizing)
                let started = ProcessInfo.processInfo.systemUptime
                let task = Task { [dictation] in await dictation.summarizeForSpeech(full, timeout: Self.summaryTimeout) }
                summaryTask = task
                let summary = await withTaskCancellationHandler {
                    await task.value
                } onCancel: {
                    task.cancel()
                }.flatMap { SpokenSummary.spoken($0, reply: full) }
                summaryTask = nil
                SuggestionCoordinator.perf("conversation summary ok=\(summary != nil) ms="
                    + "\(Int((ProcessInfo.processInfo.systemUptime - started) * 1000)) chars=\(full.count)->\(summary?.count ?? 0)")
                guard !Task.isCancelled, session != nil else { return }
                if let summary {
                    spoken = summary
                    fullReply = full
                }
            }
            if skipReading {
                // Skipped while summarizing: "read it all" still has the reply.
                fullReply = full
                spoken = ""
            }
            phase = .reading
            if !spoken.isEmpty {
                setGlow(.reading)
                _ = await speech.speak(spoken, voiceIdentifier: s.voiceIdentifier, rate: s.rate)
            }
            guard !Task.isCancelled, session != nil else { return }
            try? await Task.sleep(for: Self.afterSpeech)
            guard !Task.isCancelled, session != nil else { return }
            // The user's turn, only in the chat's own window.
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == current.app.pid else {
                show("Hunch reads replies, but answers only when the chat is in front", for: 3)
                continue
            }
            guard await showsSameChat() else {
                show("Hunch answers only in the chat the conversation started in", for: 3)
                continue
            }
            await answerTurn()
        }
    }

    /// Whether the window still shows the chat the mode started in (another one may have been opened in
    /// it). An unreadable window counts as the same: sending checks the box itself.
    private func showsSameChat() async -> Bool {
        guard let current = session, let read = await current.reader.read(sent: current.sent) else { return true }
        return watch.isSameChat(read.messages)
    }

    /// Speaks a short line without waiting for it.
    private func say(_ text: String) {
        let s = settings().conversation
        Task { _ = await speech.speak(text, voiceIdentifier: s.voiceIdentifier, rate: s.rate) }
    }

    /// Speaks and waits until done.
    private func speakAndWait(_ text: String) async {
        let s = settings().conversation
        phase = .reading
        setGlow(.reading)
        _ = await speech.speak(text, voiceIdentifier: s.voiceIdentifier, rate: s.rate)
        try? await Task.sleep(for: Self.afterSpeech)
    }

    private func listen(_ phase: ConversationCommand.Phase, noSpeech: Double) async -> DictationController.ConversationHeard {
        self.phase = .listening
        pill.hide()
        setGlow(.listening)
        let s = settings().conversation
        // The answer itself ends on the dictation shortcut when set (and it is registered); short commands
        // always on a pause. Even then, saying nothing ends the turn, and so does a very long pause, so
        // the mic never runs on to the recorder's 5-minute limit.
        let shortcut = settings().dictation.shortcut
        let byShortcut = phase == .answering && s.endTurnWithShortcut && shortcut != nil && !dictation.isShortcutRefused
        let silence = byShortcut ? Self.shortcutModePause : s.silence
        return await dictation.listenForConversation(phase: phase, silence: silence, noSpeech: noSpeech)
    }

    /// The user answers: dictated into the box, then confirmed or sent.
    /// Whether the chat's box already holds text: an answer goes in only an empty box, so the read-back,
    /// "send it" and "cancel" cover exactly what was dictated (an empty Claude box reads as "\n").
    private func boxHasText() -> Bool {
        coordinator.requestContextNow()
        guard let field = coordinator.latestContext?.context else { return false }
        let text = (field.before + field.after).filter { !"\u{200B}\u{FEFF}".contains($0) }
        return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func answerTurn() async {
        if boxHasText() {
            waitingNote = "There\u{2019}s text in the box, so I\u{2019}m not listening. Send or clear it."
            await speakAndWait("There's already text in the box. Send or clear it, and I'll listen after the next reply.")
            return
        }
        var attempts = 0
        while !Task.isCancelled, session != nil, attempts < 3 {
            attempts += 1
            let heard = await listen(.answering, noSpeech: Self.answerTimeout)
            guard !Task.isCancelled, session != nil else { return }
            switch heard {
            case .nothing:
                // Nothing said: back to waiting for the next reply.
                waitingNote = "Didn\u{2019}t hear you."
                return
            case .command(.stop), .cancelled:
                end("Voice conversation ended")
                return
            case .failed:
                end("Voice conversation stopped", problem: true)
                return
            case .inserted(let text):
                if await sendTurn(text) { return }
                // Cleared: answer again.
            case .command(.readAll):
                // The whole reply after its summary, then the mic again.
                guard let full = fullReply else { return }
                fullReply = nil
                attempts -= 1
                await speakAndWait(full)
            case .command, .words:
                return
            }
        }
    }

    /// Sends what is in the box. False when the user cleared it (to answer again).
    private func sendTurn(_ inserted: String) async -> Bool {
        var text = inserted
        let confirm = settings().conversation.confirmBeforeSend
        let delay = settings().conversation.sendDelay
        if !confirm, delay < 0.1 { return await send(text) }
        if !confirm {
            phase = .listening
            switch await listen(.autoSendPause, noSpeech: delay) {
            case .nothing, .command(.send):
                return await send(text)
            case .command(.stop), .cancelled:
                end("Voice conversation ended")
                return true
            case .command(.cancel):
                clearBox(text)
                await speakAndWait("Cleared.")
                return false
            case .command(.change(let new)):
                await replaceBox(text, with: new)
                text = new
            case .failed:
                end("Voice conversation stopped", problem: true)
                return true
            case .command(.wait), .command(.readAll), .words, .inserted:
                break  // read it back and wait, as with Confirm before send
            }
        }
        var unclear = 0
        // The user watched the words in the live-words box as they spoke: no read-back (the user's choice,
        // 2026-12-19). Without live words (no speech detector) it is read back once.
        var readBack = !dictation.lastTurnShowedWords
        while !Task.isCancelled, session != nil {
            if readBack { await speakAndWait(text) }
            readBack = false
            guard !Task.isCancelled, session != nil else { return true }
            switch await listen(.confirming, noSpeech: Self.answerTimeout) {
            case .command(.send):
                return await send(text)
            case .command(.cancel):
                clearBox(text)
                await speakAndWait("Cleared.")
                return false
            case .command(.change(let new)):
                await replaceBox(text, with: new)
                text = new
            case .command(.stop), .cancelled:
                end("Voice conversation ended. Your message is still in the box.")
                return true
            case .failed:
                end("Voice conversation stopped", problem: true)
                return true
            case .command(.wait):
                // Already waiting for a command: say so, and listen again without counting it as unclear.
                await speakAndWait("Okay, waiting.")
            case .nothing, .words, .command(.readAll), .inserted:
                unclear += 1
                guard unclear < 2 else {
                    end("Voice conversation ended. Your message is still in the box.")
                    return true
                }
                await speakAndWait(ConversationCommand.confirmHelp)
            }
        }
        return true
    }

    /// Presses Return in the chat (it must still be in front with a text box focused).
    private func send(_ text: String) async -> Bool {
        guard let current = session else { return true }
        guard await showsSameChat() else {
            end("Not sent: another chat is open. Your message is still in the box.", problem: true)
            return true
        }
        guard !Task.isCancelled, session != nil else { return true }
        coordinator.requestContextNow()
        guard coordinator.focusIsOnTextField, inserter.pressKey(36, into: current.app) else {
            end("Couldn't send: the chat's text box isn't in front. Your message is still there.", problem: true)
            return true
        }
        session?.sent.append(text)
        if (session?.sent.count ?? 0) > 50 { session?.sent.removeFirst() }
        SuggestionCoordinator.perf("conversation sent chars=\(text.count)")
        setGlow(.sent)
        return true
    }

    /// Removes `inserted` (the dictated answer, just before the caret): Shift-Left over it, then Delete.
    /// Arrow and Delete keys sit at the same place on every layout, unlike ⌘A (key code 0 is Q on
    /// AZERTY, so ⌘A would have quit the chat app), and nothing else in the box is touched.
    private func clearBox(_ inserted: String) {
        guard let app = session?.app else { return }
        for _ in 0..<inserted.count { _ = inserter.pressKey(123, shift: true, into: app) }
        _ = inserter.pressKey(51, into: app)
    }

    private func replaceBox(_ old: String, with text: String) async {
        guard let app = session?.app else { return }
        clearBox(old)
        try? await Task.sleep(for: .milliseconds(80))
        _ = await inserter.insert(text, into: app, mode: .paste, chunkSize: 16)
    }
}
