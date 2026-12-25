import AppKit
import ApplicationServices
import Foundation
import HunchCore
import HunchEndpoint
import HunchEngine
import HunchHistory
import HunchInput
import HunchMacros
import HunchModels
import HunchOverlay
import HunchPolicy
import HunchPrompt
import HunchText
import HunchWhisper

/// Dictation: the shortcut starts the microphone, the next tap (or letting go of a held press)
/// stops it; whisper.cpp transcribes, the language model Write for me uses cleans the transcript
/// up (unless that's off or fails), and the text goes in at the caret.
///
/// Every failure after recording keeps the words: a cleanup that fails or drifts falls back to the
/// raw transcript, and text that can't go into the field goes on the clipboard.
@MainActor
final class DictationController {
    private let coordinator: SuggestionCoordinator
    private let router: EngineRouter
    private let models: ModelController
    private let inserter: any TextInserting
    private let learning: LearningController?
    /// Fixes learned from the user correcting dictated text: replace rules and spelling ranks.
    let fixes: DictationFixStore
    private let settings: () -> HunchSettings
    /// Opens Settings → Model at Speech to Text (no speech model yet).
    private let openSettings: () -> Void
    /// Boost: Write for me polishes the paragraphs the dictated text went into.
    private let boost: (WriteForMeController.Dictated) -> Void

    private let recorder = MicRecorder()
    private let whisper = WhisperTranscriber()
    private let pill = DictationPill()
    /// The suggestions' pop-in, played on the dictated text at the caret before it is pasted.
    private let effects = TextEffectPlayer()
    /// A key or click arrived while the effect played: paste right away.
    private var effectInterrupted = false
    private var trigger = DictationTrigger()
    private var shortcut: DictationHotKey?
    private var escape: DictationHotKey?
    private var shortcutRefused = false
    /// EXPERIMENTAL voice instructions: a second shortcut that records the same way, but hands the
    /// raw transcript to Write for me instead of inserting it. One recorder and one pipeline serve
    /// both, so a dictation and a voice instruction can never overlap.
    private var voiceShortcut: DictationHotKey?
    private var voiceRefused: String?
    private let voice: VoiceHooks
    /// Dictations currently putting text in a field (clipboard staged); Write for me waits for them.
    private var insertsRunning = 0
    var isInserting: Bool { insertsRunning > 0 }
    /// Listening for words that go into a field, or putting them in: autocorrect and suggestions wait
    /// until the text is in (`SuggestionCoordinator.dictationHolds`).
    var holdsField: Bool {
        (start?.purpose.inserts ?? false) || insertsRunning > 0
    }

    /// Recording, working on the words, or putting them in.
    var isBusy: Bool { start != nil || pipeline != nil || recorder.isRecording || insertsRunning > 0 }

    /// What dictation needs from Write for me for voice instructions.
    struct VoiceHooks {
        /// The panel is showing / Write for me is opening or inserting.
        var panelOpen: () -> Bool = { false }
        var writeBusy: () -> Bool = { false }
        /// The instruction is ready: route it (panel refine, or the field's selection / caret).
        var deliver: (String, VoiceInstructionTarget) async -> VoiceInstructionDelivery = { _, _ in .refuse(.off) }
        /// A dictation that starts with an Ask model's name ("deepseek, …"): open that model's panel
        /// with the prompt, like typing `/deepseek …`.
        var ask: (DirectPromptAsk) -> Void = { _ in }
        /// An Ask can open now (no Ask panel or Write for me open or busy); else the words are dictated.
        var canAsk: () -> Bool = { false }
    }

    /// What a recording is for.
    enum Purpose: Equatable {
        /// Dictation: the cleaned-up text goes in at the caret.
        case dictate
        /// A voice instruction for Write for me: never inserted.
        case instruction(VoiceInstructionTarget)
        /// EXPERIMENTAL voice conversation mode: a turn that ends on silence. While answering, the
        /// words are dictated like `.dictate` (unless they are a command); in the other phases they
        /// are only handed back (`ConversationController`).
        case conversation(ConversationCommand.Phase)

        /// The words may go into the field (dictation, or answering in a conversation).
        var inserts: Bool {
            switch self {
            case .dictate, .conversation: true
            case .instruction: false
            }
        }
    }

    /// How a conversation turn ended (`listenForConversation`).
    enum ConversationHeard: Equatable {
        /// Nothing was said, or it was too short to count.
        case nothing
        case command(ConversationCommand)
        /// Dictated into the box (answering), as inserted.
        case inserted(String)
        /// Words that are no command (confirming, or the pause before an automatic send).
        case words(String)
        /// Listening couldn't start or the text couldn't go in (the pill says why).
        case failed
        /// Esc, or the conversation was stopped.
        case cancelled
    }

    private struct Start {
        var context: TextContext?
        /// The app in front when dictation started (the field's app when it was read). With no
        /// readable field the text is pasted into it blind (`DictationBlindInsert`).
        var app: AppIdentity?
        var geometry: CaretGeometry?
        var at: ContinuousClock.Instant
        var model: URL
        var windowTitle: String?
        /// Hunch is off or doesn't learn where dictation started: no log, no learning, no context.
        var keepNothing: Bool
        /// This dictation's tag in `runs`.
        var run: Int
        var purpose: Purpose = .dictate
    }
    private var start: Start?
    /// Only the current dictation's work may clear `start`, `pipeline`, `writer` and Esc.
    private var runs = DictationRuns()
    private var pipeline: Task<Void, Never>?
    /// Reads the start of the clean-up prompt while the user speaks (`prefillCleanup`).
    private var prefillTask: Task<Void, Never>?
    /// Stops the recording at the recorder's limit (it keeps no audio past it).
    private var limitTask: Task<Void, Never>?
    private var writer: (any WriteGenerating)?
    /// The conversation turn being listened for, its result so far, and its end-of-turn detector.
    private var conversationWait: CheckedContinuation<ConversationHeard, Never>?
    private var conversationResult: ConversationHeard = .nothing
    private var silenceGate: SilenceGate?
    /// Ends a conversation turn whose audio stopped (`SilenceGate.stalled`): a mic route change stops
    /// the recorder's engine, and with no audio the gate would never end the turn.
    private var stallWatch: Task<Void, Never>?
    /// Silero voice activity detection for conversation turns (nil: the bundled model is missing, so
    /// the turn ends on mic level instead). Loaded on the first conversation turn.
    private lazy var speechDetector: SpeechDetector? = Bundle.main
        .url(forResource: "ggml-silero-v5.1.2", withExtension: "bin").flatMap { SpeechDetector(model: $0) }
    /// The turn's gate is fed Silero's speech probabilities, not mic levels.
    private var gateHearsVoice = false
    /// Samples already given to the detector, and whether it is still working on the last batch.
    private var detectorIndex = 0
    private var detectorBusy = false
    /// Counts conversation turns, so a detector answer from an earlier turn is dropped.
    private var detectorTurn = 0

    // Live words (voice conversation answers): each phrase, cut at a short pause, is transcribed and
    // typed into the box while the user speaks; the cleaned answer replaces it at the end.
    /// Where the current phrase starts in the recording, and whether it has speech yet.
    private var phraseStart = 0
    private var phraseSpoke = false
    private var phraseQuietSince: Double?
    /// Phrases are transcribed in order, one after another; closed once the turn ends.
    private var previewChain: Task<Void, Never>?
    private var previewOpen = false
    /// The phrases so far: Whisper's text once it's in, before that Apple's rough words (if on). The
    /// phrase being spoken is number `phraseCount`.
    private var phraseCount = 0
    private var phraseWords: [Int: String] = [:]
    /// The language Whisper heard in each phrase, and the one most of them are in (one short phrase is
    /// easily misheard).
    private var phraseLanguages: [Int: String] = [:]
    private var spokenLanguage: String? {
        Dictionary(grouping: phraseLanguages.values, by: { $0 }).max { ($0.value.count, $1.key) < ($1.value.count, $0.key) }?.key
    }
    private var roughWords: [Int: String] = [:]
    /// The live words: drawn like a suggestion right after the caret while they fit on its line, then
    /// in Hunch's own box above the text box for the rest of the run (the field is left alone until
    /// the end). The ghost is dictation's own, not the suggestions' presenter.
    private let liveGhost = GhostOverlayPresenter()
    private var liveGhostShown = false
    private let liveBox = LiveWordsBubble()
    /// This run's live words moved to the box; they don't go back to the ghost until the next run.
    private var liveInBox = false
    /// Apple's rough words, and the samples already given to it.
    private let rough = RoughRecognizer()
    private var roughIndex = 0
    /// The last answer turn showed its words in the box as they were said.
    private(set) var lastTurnShowedWords = false
    /// Regular dictation's ridge along the field's box (the pill stays for where the box isn't found).
    private let glow = ConversationGlow()
    private var glowFollow: Task<Void, Never>?
    /// Where each phrase starts in the recording (samples), for the final pass of chunked cleanup; and
    /// where the last phrase was cut.
    private var phraseStarts: [Int: Int] = [:]
    private var lastCut = 0
    /// How long the user paused after each phrase (seconds), known once the next one starts; a phrase
    /// cut for length has none. Only for perf.log's pause line.
    private var phrasePauses: [Int: Double] = [:]
    /// The phrase last cut at a pause, and when that pause began.
    private var pauseAfter: (phrase: Int, since: Double)?
    /// How far before a phrase's first speech its audio starts (Silero answers in windows).
    static let phraseLeadSamples = 3_200

    // Chunked cleanup (docs/features/dictation-live-words.md): with live words and cleanup on, finished
    // sentences are cleaned up two at a time while the user talks (`DictationChunks`).
    private var chunking = false
    private var chunks = DictationChunkLedger()
    /// The chunk at the cleanup model (one at a time).
    private var chunkTask: Task<Void, Never>?
    /// This run's cleanup inputs, worked out once at the start (`cleanupPlan`); also the phrase passes'
    /// names hint.
    private var livePlan: CleanupPlan?
    private var livePlanTask: Task<Void, Never>?
    /// The next draw crossfades: a chunk just settled.
    private var settleFade = false
    /// The user stopped and the final pass runs: the box sweeps from the last settled chunk on.
    private var finalPass = false
    /// The user stopped and only the words after the last settled chunk are cleaned (tail-only end):
    /// only they sweep.
    private var tailOnlyStop = false
    /// When the user stopped, and where the time went from there (one perf.log line per dictation).
    private var stoppedAt: ContinuousClock.Instant?
    private var finishTiming: DictationFinishTiming?
    /// Phrase Whisper time while the current chunk is at the model (GPU contention, perf.log).
    private var chunkPhraseWhisperMs = 0

    /// A pause this long ends a phrase; a phrase this long is cut at its next dip.
    static let phrasePause = 0.4
    static let phraseMaxSamples = 6 * 16_000
    /// The voice conversation takes a dictation shortcut press (true) while it reads a reply.
    var conversationPress: (() -> Bool)?
    /// What a conversation turn is doing, for voice conversation's glowing line.
    enum ConversationActivity { case level(Float), transcribing }
    var conversationActivity: ((ConversationActivity) -> Void)?

    /// Voice conversation shows recording and transcribing as its own line, not this pill.
    func setConversationIndicator(_ on: Bool) {
        conversing = on
        pill.quietProgress = on
    }
    private var conversing = false

    /// Dictated text being watched for the user's fixes, and the fixes seen so far.
    private struct Watch {
        var field: FieldID
        var inserted: String
        var chat: Bool
        var appKey: String?
        /// Also add fixed words to the learned words (only with "Learn from my writing" on).
        var learnWords: Bool
        var found: [DictationText.Correction] = []
    }
    private var watch: Watch?
    private var watchTask: Task<Void, Never>?
    /// How long dictated text is watched for fixes at most.
    static let watchLimit: Duration = .seconds(120)

    /// What the last insert put in the field, and Boost's offer for it while the pill shows it.
    private var lastInserted: WriteForMeController.Dictated?
    private var boostOffer: WriteForMeController.Dictated?
    /// How long the pill offers Boost.
    static let boostSeconds = 10.0

    /// The last dictation, for "Paste last dictation" (memory only).
    private(set) var lastText: String?
    private(set) var lastRaw: String?

    /// How long to wait for a fresh focus read before refusing dictation outside a text field.
    static let fieldRecheck: Duration = .milliseconds(200)
    /// Recordings shorter than this are an accidental press.
    static let minimumSeconds = 0.3
    /// How long the cleanup may take before the raw transcript goes in instead.
    static let cleanupTimeout: Duration = .seconds(20)

    init(coordinator: SuggestionCoordinator, router: EngineRouter, models: ModelController,
         inserter: any TextInserting, learning: LearningController?, fixes: DictationFixStore,
         settings: @escaping () -> HunchSettings, openSettings: @escaping () -> Void,
         boost: @escaping (WriteForMeController.Dictated) -> Void, voice: VoiceHooks = VoiceHooks()) {
        self.boost = boost
        self.voice = voice
        self.coordinator = coordinator
        self.router = router
        self.models = models
        self.inserter = inserter
        self.learning = learning
        self.fixes = fixes
        self.settings = settings
        self.openSettings = openSettings
        shortcut = DictationHotKey(onPress: { [weak self] in self?.pressed() },
                                   onRelease: { [weak self] in self?.released() })
        escape = DictationHotKey(onPress: { [weak self] in self?.cancel() })
        voiceShortcut = DictationHotKey(onPress: { [weak self] in self?.voicePressed() },
                                        onRelease: { [weak self] in self?.voiceReleased() })
    }

    /// Why the voice instruction shortcut isn't registered (another Hunch shortcut has the keys,
    /// or the system refused it); nil when it is, or when the feature is off.
    var voiceShortcutProblem: String? { voiceRefused }

    /// The system refused the shortcut (another app holds it); Settings → Shortcuts says so.
    var isShortcutRefused: Bool { shortcutRefused }

    /// Settings changed: register the shortcut again.
    func apply(_ settings: HunchSettings) {
        let chord = settings.dictation.enabled ? settings.dictation.shortcut : nil
        shortcutRefused = !(shortcut?.register(chord) ?? true)
        if chord == nil, recorder.isRecording, start?.purpose == .dictate { cancel() }
        let voiceOn = settings.experimentalVoiceInstructions && settings.dictation.enabled
        let voiceChord = voiceOn ? settings.voiceInstruction.shortcut : nil
        if let clash = VoiceInstruction.conflict(voiceChord, dictation: chord, bindings: settings.bindings) {
            voiceShortcut?.register(nil)
            voiceRefused = "\(clash) already uses these keys. Pick another shortcut."
        } else {
            voiceRefused = voiceShortcut?.register(voiceChord) ?? true ? nil
                : "macOS or another app already uses these keys. Pick another shortcut."
        }
        if voiceChord == nil, recorder.isRecording, case .instruction = start?.purpose { cancel() }
    }

    // MARK: Shortcut

    private func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func pressed() {
        logShortcut("press")
        // A conversation answer: the dictation shortcut ends it (the mic opened by itself).
        if recorder.isRecording, case .conversation = start?.purpose {
            trigger.reset()
            silenceGate = nil
            finish()
            return
        }
        // A voice instruction is recording: only its own shortcut stops it.
        if recorder.isRecording, start?.purpose != .dictate { return }
        // A conversation is reading a reply: the press skips to the answer instead of dictating.
        if !recorder.isRecording, pipeline == nil, conversationPress?() == true { return }
        // Busy with the last one: a press doesn't start another.
        if pipeline != nil, !recorder.isRecording { return }
        switch trigger.keyDown(at: now()) {
        case .start: begin()
        case .stop: finish()
        case .none: break
        }
    }

    /// Debug log: what the shortcut press looked like (which key the keyboard tap saw last, who
    /// posted it, how long ago, the front app, a text field or not), to find presses nobody made.
    private func logShortcut(_ what: String) {
        guard PromptDebugLog.isEnabled else { return }
        var line = "dictation \(what) phase=\(trigger.phase) recording=\(recorder.isRecording)"
        if let key = KeyboardMonitor.lastKey {
            let ago = Int((now() - key.at) * 1000)
            let app = NSRunningApplication(processIdentifier: key.sourcePID)?.bundleIdentifier ?? "-"
            line += " lastKey=\(key.chord.keyCode)/0x\(String(key.chord.modifiers, radix: 16)) agoMs=\(ago)"
                + " hardware=\(key.fromHardware) ours=\(key.ours) sourcePID=\(key.sourcePID) sourceApp=\(app)"
        } else {
            line += " lastKey=none"
        }
        line += " front=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-")"
        line += " field=\(coordinator.latestContext != nil)"
        PromptDebugLog.note(line, file: "perf.log")
    }

    private func released() {
        logShortcut("release")
        if recorder.isRecording, start?.purpose != .dictate { return }
        if trigger.keyUp(at: now()) == .stop { finish() }
    }

    // MARK: Voice instructions (experimental)

    private func voicePressed() {
        logShortcut("voice press")
        if recorder.isRecording {
            // Dictating: the voice shortcut doesn't touch it.
            guard case .instruction = start?.purpose else { return }
            _ = trigger.keyDown(at: now())  // the stopping press of a tap
            return
        }
        guard trigger.keyDown(at: now()) == .start else { return }
        beginVoice(retried: false)
    }

    private func voiceReleased() {
        logShortcut("voice release")
        guard recorder.isRecording, case .instruction = start?.purpose else {
            // A refused or late start: the press counted as a tap.
            if !recorder.isRecording, start == nil, pipeline == nil { trigger.reset() }
            return
        }
        if trigger.keyUp(at: now()) == .stop { finish() }
    }

    /// Checks where the instruction would go, then records like dictation. A field the focus read
    /// hasn't caught up with yet gets one more look, like dictation's.
    private func beginVoice(retried: Bool) {
        let settings = settings()
        coordinator.requestContextNow()
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let state = VoiceInstructionRoute.PressState(
            featureOn: settings.experimentalVoiceInstructions, dictationEnabled: settings.dictation.enabled,
            panelOpen: voice.panelOpen(), writeBusy: voice.writeBusy(),
            speechBusy: pipeline != nil || recorder.isRecording,
            secureInput: SecureInputProbe.isSecureEventInputEnabled() != false
                || coordinator.dictationPrivacy(frontmostBundleID: front) == .refuse,
            readableField: coordinator.latestContext != nil)
        switch VoiceInstructionRoute.atPress(state) {
        case .success(let target):
            begin(purpose: .instruction(target))
        case .failure(.noField) where !retried:
            Task { [weak self] in
                try? await Task.sleep(for: Self.fieldRecheck)
                guard let self, self.start == nil, !self.recorder.isRecording else { return }
                let held = self.trigger.phase != .idle
                self.beginVoice(retried: true)
                // Let go meanwhile: it was a tap, so the next press stops it.
                if self.recorder.isRecording, !held {
                    _ = self.trigger.keyDown(at: self.now())
                    _ = self.trigger.keyUp(at: self.now())
                }
            }
        case .failure(let why):
            trigger.reset()
            logShortcut("voice refused: \(why.rawValue)")
            NSSound.beep()
            pill.show(.message(VoiceInstruction.message(why), isProblem: true),
                      near: coordinator.latestContext?.geometry.caretRect ?? .zero)
            pill.hide(after: 2.5)
        }
    }

    /// The transcript of a voice instruction: lightly trimmed (no cleanup pass), shown in the pill,
    /// and handed to Write for me. Never inserted, never kept for "Paste last dictation".
    private func deliverInstruction(_ raw: String, target: VoiceInstructionTarget) async {
        guard let text = VoiceInstruction.clean(raw) else {
            pill.show(.message("Didn't catch that", isProblem: false))
            pill.hide(after: 2)
            return
        }
        pill.show(.message(VoiceInstruction.heard(text), isProblem: false))
        guard !Task.isCancelled else { return }
        let delivery = await voice.deliver(text, target)
        if case .refuse(let why) = delivery {
            NSSound.beep()
            pill.show(.message(VoiceInstruction.message(why), isProblem: true))
            pill.hide(after: 3)
        } else {
            pill.hide(after: 1.5)
        }
    }

    // MARK: Recording

    private func begin(purpose: Purpose = .dictate) {
        // Write for me is putting a draft in (or opening): a dictation's paste would share its clipboard
        // staging, so wait for it. (Voice instructions check this with their own message.)
        if purpose.inserts, voice.writeBusy() {
            trigger.reset()
            NSSound.beep()
            pill.show(.message("Write for me is still putting its text in", isProblem: false))
            pill.hide(after: 2)
            return
        }
        // A new dictation ends the watch on the last one.
        endWatch()
        boostOffer = nil
        guard SecureInputProbe.isSecureEventInputEnabled() == false else {
            trigger.reset()
            NSSound.beep()
            pill.show(.message("Dictation is off in password fields", isProblem: true))
            pill.hide(after: 2.5)
            return
        }
        guard let model = speechModelURL() else {
            trigger.reset()
            pill.show(.message("Download a speech model in Settings → Performance & Models", isProblem: true))
            pill.hide(after: 4)
            openSettings()
            return
        }
        switch MicRecorder.permission {
        case .authorized: break
        case .notDetermined:
            trigger.reset()
            Task {
                if await MicRecorder.requestPermission() {
                    pill.show(.message("Microphone allowed. Press the shortcut again to dictate.", isProblem: false))
                    pill.hide(after: 3)
                }
            }
            return
        default:
            trigger.reset()
            pill.show(.message("Allow Hunch to use the microphone in System Settings", isProblem: true))
            pill.hide(after: 4)
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
            return
        }
        coordinator.requestContextNow()
        // A voice instruction checked where it goes already (`VoiceInstructionRoute.atPress`).
        if case .conversation = purpose, !coordinator.focusIsOnTextField {
            pill.show(.message("Click into the chat's text box", isProblem: true), near: .zero)
            pill.hide(after: 2.5)
            return
        }
        if purpose == .dictate, !coordinator.focusIsOnTextField {
            // The focus read may lag a just-clicked field: look again shortly before refusing.
            trigger.reset()
            Task { [weak self] in
                try? await Task.sleep(for: Self.fieldRecheck)
                guard let self, self.start == nil, !self.recorder.isRecording else { return }
                guard self.coordinator.focusIsOnTextField else {
                    self.logShortcut("refused: no text field")
                    NSSound.beep()
                    self.pill.show(.message("Click into a text box to dictate", isProblem: true), near: .zero)
                    self.pill.hide(after: 2.5)
                    return
                }
                self.begin()
                // A press that started it late counts as a tap: the next press stops it.
                guard self.recorder.isRecording else { return }
                _ = self.trigger.keyDown(at: self.now())
                _ = self.trigger.keyUp(at: self.now())
            }
            return
        }
        let privacy = coordinator.dictationPrivacy(frontmostBundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        guard !purpose.inserts || privacy != .refuse else {
            trigger.reset()
            NSSound.beep()
            pill.show(.message("Dictation is off in this app", isProblem: true))
            pill.hide(after: 2.5)
            return
        }
        let keepNothing = privacy == .keepNothing
        let latest = coordinator.latestContext
        let front = NSWorkspace.shared.frontmostApplication
        let app = latest?.context.app ?? front.flatMap { front in
            front.bundleIdentifier.map {
                AppIdentity(bundleID: $0, pid: front.processIdentifier, localizedName: front.localizedName)
            }
        }
        // Every run starts with no chunks: `process` reads them, also in a run without live words.
        endChunking()
        phraseStarts = [:]
        lastCut = 0
        phrasePauses = [:]
        pauseAfter = nil
        start = Start(context: latest?.context, app: app, geometry: latest?.geometry, at: .now, model: model,
                      windowTitle: keepNothing ? nil : latest.flatMap { Self.windowTitle(pid: $0.context.app.pid) },
                      keepNothing: keepNothing, run: runs.next(), purpose: purpose)
        coordinator.replies?.holdForVoice("dictation", true)
        if purpose.inserts { coordinator.holdForDictation() }
        // Live words in regular dictation: a readable field, the switch on, and the pause detector.
        if purpose == .dictate, settings().dictation.liveWords, latest != nil, let detector = speechDetector {
            detector.reset()
            resetLiveWords(open: true)
        }
        do {
            if case .conversation = purpose {
                try recorder.start { [weak self] level in self?.micLevel(level) }
            } else if purpose == .dictate {
                try recorder.start { [weak self] level in self?.micLevel(level) }
            } else {
                try recorder.start { _ in }
            }
        } catch {
            trigger.reset()
            dropPreview()
            start = nil
            coordinator.replies?.holdForVoice("dictation", false)
            coordinator.requestFreshReadNow()
            pill.show(.message("Couldn't start the microphone", isProblem: true))
            pill.hide(after: 3)
            return
        }
        if previewOpen {
            startRough(app: app)
            chunking = purpose == .dictate && settings().dictation.cleanupEnabled
            startLivePlan()
        }
        // The model loads while the user speaks.
        whisper.preload(model)
        // So does the start of the clean-up prompt.
        prefillTask?.cancel()
        if let started = start {
            prefillTask = Task { [weak self] in await self?.prefillCleanup(started) }
        }
        escape?.register(KeyChord(keyCode: 53))
        limitTask?.cancel()
        limitTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(MicRecorder.maxSeconds))
            guard !Task.isCancelled, let self, self.recorder.isRecording else { return }
            self.logShortcut("limit")
            self.finish()
        }
        if purpose == .dictate, let pid = latest?.context.field.pid, let run = start?.run {
            // The ridge needs a moment to find the box: the pill only shows if it doesn't.
            startGlow(pid: pid, run: run)
            let caret = latest?.geometry.caretRect ?? .zero
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                guard let self, self.start?.run == run, self.recorder.isRecording, self.glow.state == nil else { return }
                self.pill.show(.recording, near: caret)
            }
        } else {
            pill.show(.recording, near: latest?.geometry.caretRect ?? .zero)
        }
        // The privacy decision above used the last focus read, which may be from before the press (a Tab
        // into a card-number field just now). Look again once a fresh read is in: follow the field that
        // has the focus, or stop where dictation is off. Recording goes on meanwhile.
        if purpose == .dictate, let run = start?.run {
            Task { [weak self] in
                try? await Task.sleep(for: Self.pressRecheck)
                self?.recheckStart(run: run)
                // Then keep looking while recording, only to stop where dictation is off (a Tab into a
                // card-number field mid-dictation): the recording still belongs to the field focused
                // just after the press, and goes nowhere else.
                while let self, self.recorder.isRecording, self.start?.run == run {
                    try? await Task.sleep(for: Self.recheckEvery)
                    self.recheckStart(run: run, follow: false)
                }
            }
        }
    }

    /// How long after the press the field is looked at again (`recheckStart`).
    static let pressRecheck: Duration = .milliseconds(150)
    /// …and how often after that, until the recording ends.
    static let recheckEvery: Duration = .milliseconds(400)

    /// A newer focus read than the one dictation started with, for another field: with `follow` (the
    /// look just after the press) the recording now belongs to that field, with its own privacy; either
    /// way a field where dictation is off stops it. A password or card field is never read, so there the
    /// newest read is a block, not a field.
    private func recheckStart(run: Int, follow: Bool = true) {
        guard var current = start, current.run == run, current.purpose == .dictate, recorder.isRecording else { return }
        let latest = coordinator.latestContext
        if let latest, latest.context.field == current.context?.field { return }
        let privacy = coordinator.dictationPrivacy(frontmostBundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        if privacy == .refuse {
            logShortcut("stopped: the focus moved to a field where dictation is off")
            cancel()
            NSSound.beep()
            pill.show(.message("Dictation is off in this app", isProblem: true))
            pill.hide(after: 2.5)
            return
        }
        guard follow, let latest else { return }
        current.context = latest.context
        current.geometry = latest.geometry
        current.app = latest.context.app
        current.keepNothing = privacy == .keepNothing
        current.windowTitle = current.keepNothing ? nil : Self.windowTitle(pid: latest.context.app.pid)
        start = current
        if previewOpen { startLivePlan() }
        logShortcut("followed the focus to a new field")
    }

    /// Esc: drop the recording, or stop the work on it. `quiet`: no pill (a conversation turn where
    /// nothing was said).
    private func cancel(quiet: Bool = false) {
        limitTask?.cancel()
        trigger.reset()
        _ = recorder.stop()
        // The cancelled work winds down on its own; it must not touch the next dictation.
        runs.next()
        pipeline?.cancel()
        pipeline = nil
        prefillTask?.cancel()
        prefillTask = nil
        whisper.cancel()
        writer?.cancelWrites()
        writer = nil
        endChunking()
        let wasInstruction = start.map { $0.purpose != .dictate } ?? false
        let wasConversation = if case .conversation = start?.purpose { true } else { false }
        endGlow()
        dropPreview()
        start = nil
        escape?.unregister()
        // Autocorrect and suggestions come back (`holdsField`) with a fresh read, also of an unchanged field.
        coordinator.requestFreshReadNow()
        if wasConversation || quiet {
            pill.hide()
            endConversationTurn(quiet ? .nothing : .cancelled)
            return
        }
        pill.show(.message(wasInstruction ? "Voice instruction cancelled" : "Dictation cancelled", isProblem: false))
        pill.hide(after: 1.2)
    }

    private func finish() {
        limitTask?.cancel()
        trigger.reset()
        stoppedAt = .now
        finishTiming = DictationFinishTiming(stop: now(), fadeSeconds: Self.previewFade)
        // A read of the field taken from now on is fresh enough to paste with (`freshRead`): ask now, so
        // one is usually in by the time the text is ready.
        coordinator.requestContextNow()
        // One last look at the field before anything is transcribed; a field with dictation off stops here.
        if let run = start?.run {
            recheckStart(run: run, follow: false)
            guard start?.run == run else { return }
        }
        let samples = recorder.stop()
        guard let start else { return }
        let seconds = Double(samples.count) / WhisperTranscriber.sampleRate
        guard seconds >= Self.minimumSeconds else {
            dropPreview()
            self.start = nil
            escape?.unregister()
            pill.hide()
            endGlow()
            coordinator.requestFreshReadNow()
            endConversationTurn(.nothing)
            return
        }
        pill.show(.working("Transcribing…"))
        if glow.state != nil { glow.show(.typing) }
        if case .conversation = start.purpose { conversationActivity?(.transcribing) }
        conversationResult = .nothing
        pipeline = Task { [weak self] in
            await self?.process(samples, seconds: seconds, start: start)
            guard let self, self.runs.isCurrent(start.run) else { return }
            self.pipeline = nil
            self.start = nil
            self.escape?.unregister()
            self.endGlow()
            self.logFinish(dictated: start.purpose == .dictate)
            self.coordinator.requestFreshReadNow()
            self.endConversationTurn(self.conversationResult)
        }
    }

    // MARK: Pipeline

    private func process(_ samples: [Float], seconds: Double, start: Start) async {
        let settings = settings()
        let dictation = settings.dictation
        let sources = Self.contextSources(keepNothing: start.keepNothing)
        // Chunked cleanup: a chunk still at the model is dropped; its sentences go to the final pass.
        if let task = chunkTask {
            task.cancel()
            await task.value
            // Cancelled meanwhile: everything below may already be the next run's.
            guard !Task.isCancelled else { return }
            chunkTask = nil
        }
        chunks.drop()
        // This run's chunks as they stand now: what the final pass works from.
        let ledger = chunks
        // Each phrase's pause and whether it ended a sentence, to compare with how the user speaks.
        if phraseCount > 0 {
            SuggestionCoordinator.perf("dictation pauses "
                + DictationChunks.pauseReport(phrases: phraseWords, pauses: phrasePauses, count: phraseCount))
        }
        livePlanTask?.cancel()
        // Live words: wait for the last phrase, then the ghost or box stays up, its text pulsing, until
        // the cleaned text is in the field under it (or nothing goes in: then it just goes).
        await closePreview()
        guard !Task.isCancelled else { return }
        await hearLastWords(samples)
        guard !Task.isCancelled else { return }
        finishTiming?.mark(.heard, at: now())
        defer {
            finalPass = false
            tailOnlyStop = false
            removePreview()
        }
        // Light and Standard with settled chunks: no full final pass, only the words after the last chunk
        // are cleaned (`DictationChunkLedger.tailPlan`). Thorough and Polished keep the full final pass.
        let tailPlan = start.purpose == .dictate && chunking && dictation.cleanupEnabled
            && DictationChunkLedger.endsWithTailOnly(dictation.preset)
            ? ledger.tailPlan(phrases: phraseWords, phraseCount: phraseCount) : nil
        // Settled chunks: only the last one and what came after it are left (`DictationChunkLedger.finalPlan`).
        var early = chunking && !ledger.settled.isEmpty ? ledger.finalPlan(phrases: phraseWords) : nil
        // No phrase start to transcribe from (never expected): the whole recording, nothing kept.
        if let final = early, final.redoFrom > 0, final.redoFrom < phraseCount,
           audioStart(ofPhrase: final.redoFrom, in: samples) == nil {
            early = DictationChunkLedger.FinalPlan(kept: [], redoFrom: 0)
        }
        if early != nil, tailPlan == nil {
            finalPass = true
            drawPreview()
        }
        tailOnlyStop = tailPlan != nil
        pulsePreview()
        var log = DictationLog(seconds: seconds, model: start.model.lastPathComponent, toggles: sources,
                               preset: dictation.cleanupEnabled ? dictation.preset.rawValue : "off")
        // Dictation log: with debug logging on, and never where Hunch keeps nothing.
        let keepLog = settings.debugLogging && !start.keepNothing
        // The plan the chunks were cleaned with, so the final prompt matches theirs (and the cache).
        let plan: CleanupPlan
        if let live = livePlan, live.run == start.run {
            plan = live
        } else {
            plan = await cleanupPlan(start, settings: settings)
        }
        let policy = plan.policy, chat = plan.chat
        let shape = chat.shape
        let traditional = plan.traditional
        let spellings = plan.spellings

        var text: String
        var isRaw: Bool
        let fullRaw: String
        let tailEnd: (text: String, isRaw: Bool, fullRaw: String)?
        if let tailPlan {
            tailEnd = await tailOnlyEnd(tailPlan, ledger: ledger, samples: samples, start: start, plan: plan,
                                        settings: settings, log: &log)
            guard !Task.isCancelled else { return }
        } else {
            tailEnd = nil
        }
        if let tailEnd {
            (text, isRaw, fullRaw) = tailEnd
        } else {
            if tailPlan != nil, early != nil {
                // The tail-only end couldn't hear the last words: the full final pass after all.
                finalPass = true
                tailOnlyStop = false
                drawPreview()
                pulsePreview()
            }
            // Speech to text: the whole recording, or with settled chunks only from the last one's first
            // phrase on (mapped by phrase number to the audio, never by searching the text). A phrase that
            // chunk starts inside of isn't heard again: the rest of its text is in the plan (`heard`).
            let sttStart = ContinuousClock.now
            let audio: ArraySlice<Float>
            if let early, early.redoFrom > 0 {
                audio = audioStart(ofPhrase: early.redoFrom, in: samples).map { samples[$0...] } ?? []
            } else {
                audio = samples[...]
            }
            if early != nil { log.chunksEarly = ledger.settled.count }
            var heardText = ""
            do {
                if !audio.isEmpty || early == nil {
                    let transcript = try await whisper.transcribe(Array(audio), model: start.model,
                                                                  prompt: plan.whisperPrompt)
                    heardText = transcript.text
                    log.language = transcript.language
                }
            } catch {
                guard !Task.isCancelled else { return }
                // With settled chunks, the phrases' own Whisper texts stand in for the end (the last words
                // after the last pause may be missing; nothing settled is lost).
                if let early {
                    let tail = heardPhrases().dropFirst(early.redoFrom)  // `early.heard` goes in front below
                    heardText = LiveWords.joined(Array(tail))
                    SuggestionCoordinator.perf("dictation final pass: Whisper failed (\(Self.describe(error))), "
                        + "using the phrases' text")
                } else {
                    // A conversation turn that failed is not "nothing said": the pre-send pause would send.
                    if case .conversation = start.purpose { conversationResult = .failed }
                    pill.show(.message("Couldn't transcribe: \(Self.describe(error))", isProblem: true))
                    pill.hide(after: 4)
                    return
                }
            }
            guard !Task.isCancelled else { return }
            log.whisperMs = Self.ms(since: sttStart)
            var raw = DictationText.scrubTranscript(heardText)
            if let early, !early.heard.isEmpty {
                raw = LiveWords.joined([DictationText.droppingFillers(early.heard, language: spokenLanguage), DictationText.isEmptySpeech(raw) ? "" : raw])
            }
            if traditional { raw = HanScript.traditional(raw) }
            raw = DictationText.applyFixes(fixes.fixes, to: raw).text
            // With settled chunks: the text kept as it is, and the whole raw transcript (log, chat style).
            let kept = early?.kept ?? []
            fullRaw = kept.isEmpty ? raw
                : DictationChunks.join(ledger.settled.dropLast().map(\.raw) + [raw])
            if case .instruction(let target) = start.purpose {
                await deliverInstruction(raw, target: target)
                return
            }
            if case .conversation(let phase) = start.purpose {
                if let command = ConversationCommand.parse(raw, phase: phase) {
                    conversationResult = .command(command)
                    pill.hide()
                    return
                }
                if phase != .answering {
                    conversationResult = raw.isEmpty || DictationText.isEmptySpeech(raw) ? .nothing : .words(raw)
                    pill.hide()
                    return
                }
            }
            log.raw = fullRaw
            if early != nil, raw.isEmpty || DictationText.isEmptySpeech(raw) {
                // Nothing heard at the end (Whisper gave nothing back): the settled text, last chunk too.
                raw = ledger.settled.last?.raw ?? ""
            }
            guard !raw.isEmpty, !DictationText.isEmptySpeech(raw) else {
                pill.show(.message("Didn't catch that", isProblem: false))
                pill.hide(after: 2)
                log.outcome = "nothing heard"
                if keepLog { log.write() }
                return
            }
            lastRaw = fullRaw

            // Voice macros: a keyword at the start ("calculate …", an Ask model's name) runs the macro instead.
            // (Chunks are only made when the start is no macro.)
            if start.purpose == .dictate, early == nil, let match = voiceMacro(raw, start: start, policy: policy, settings: settings) {
                log.outcome = "voice macro (\(match.kind.rawValue))"
                let handled = await runVoiceMacro(match, start: start, policy: policy)
                if handled {
                    if keepLog { log.write() }
                    return
                }
                log.outcome = ""
            }

            // Cleanup.
            text = raw
            isRaw = true
            if dictation.cleanupEnabled {
                pill.show(.working("Cleaning up…"))
                var context = plan.context
                context.settledText = DictationChunks.readOnly(kept)
                log.contextTokens = Self.contextTokens(context)
                let cleanupStart = ContinuousClock.now
                let result = await cleanUp(raw, preset: dictation.preset, shape: shape, chatStyle: chat.style,
                                           context: context, policy: policy, settings: settings, run: start.run)
                guard !Task.isCancelled else { return }
                log.cleanupMs = Self.ms(since: cleanupStart)
                switch result {
                case .cleaned(let cleaned, let via):
                    text = traditional ? HanScript.traditional(cleaned) : cleaned
                    if early != nil { text = DictationText.keepingBreaks(text, raw: raw) }
                    isRaw = false
                    log.outcome = "cleaned (\(via))"
                case .fellBack(let why):
                    log.outcome = "raw: \(why)"
                    // Settled chunks: the last one keeps its cleaned text, followed by what was heard after
                    // it (`textAfterChunks`), instead of all of it raw.
                    if let early, early.kept.count == ledger.settled.count - 1, let cleanedLast = ledger.settled.last?.cleaned,
                       var tail = await textAfterChunks(ledger, samples: samples, start: start, plan: plan) {
                        guard !Task.isCancelled else { return }
                        if traditional { tail = HanScript.traditional(tail) }
                        tail = DictationText.applyFixes(fixes.fixes, to: tail).text
                        text = DictationChunks.join([cleanedLast, tail], keepsEdges: true)
                        isRaw = false
                        log.outcome += " (last chunk kept cleaned)"
                    }
                }
            } else {
                log.outcome = "raw: cleanup off"
            }
            if let early {
                // The settled chunks, then the final pass's text in place of the last one's.
                log.finalWords = DictationChunks.wordCount(raw)
                log.finalMs = Self.ms(since: sttStart)
                SuggestionCoordinator.perf("dictation final pass mode=full chunksEarly=\(ledger.settled.count) "
                    + "kept=\(early.kept.count) words=\(log.finalWords ?? 0) whisperMs=\(log.whisperMs ?? 0) "
                    + "cleanupMs=\(log.cleanupMs ?? 0) totalMs=\(log.finalMs ?? 0) \(log.outcome)")
                text = DictationChunks.join(kept + [text])
                if !kept.isEmpty { isRaw = false }
            }
        }
        // The cleanup may have "fixed" a learned word back, or kept chat-style capitals.
        text = DictationText.applyFixes(fixes.fixes, to: text).text
        if shape == .message {
            text = DictationText.chatStyle(text, transcript: fullRaw, style: chat.style)
            text = DictationText.chatShorthand(text, profile: chat.shorthand)
        }
        log.shape = shape.rawValue
        log.cleaned = text
        lastText = text
        finishTiming?.mark(.clean, at: now())

        // Insert.
        lastInserted = nil
        let learn = DictationLearning.decide(
            learnFromFixes: dictation.learnFromFixes, learnFromWriting: settings.learning.enabled,
            appAllowsLearning: policy.learningAllowed, surface: start.context?.metadata.surface,
            keepNothing: start.keepNothing)
        // The words were already shown: the ghost or box stays over the field while the cleaned text
        // is pasted under it, and fades once the field shows it, without the pop-in. A failed insert
        // takes it down at once (the deferred `removePreview`).
        let showedWords = liveBox.isVisible || liveGhostShown
        let inserted = await insert(text, start: start, chat: shape == .message, raw: isRaw,
                                    names: Set(spellings), learn: learn, effect: !showedWords,
                                    landed: showedWords ? { [weak self] in self?.fadeOutPreview() } : nil)
        if inserted, showedWords { fadeOutPreview() }
        log.inserted = inserted
        if keepLog { log.write() }
        guard !Task.isCancelled else { return }
        if case .conversation = start.purpose {
            conversationResult = inserted ? .inserted(text) : .failed
            if inserted { pill.hide() } else {
                pill.show(.message("The text box changed: the text is on the clipboard", isProblem: true))
                pill.hide(after: 4)
            }
            return
        }
        if !inserted {
            pill.show(.message("The text box changed: the text is on the clipboard", isProblem: true))
            pill.hide(after: 4)
        } else if dictation.boostAfterDictation, let offer = lastInserted {
            offerBoost(offer)
        } else {
            pill.hide()
        }
    }

    /// Speech after the last cut that the detector hadn't judged yet at the stop, or judged too quiet
    /// (a short last word): one more look at the end of the recording, with a lower bar, so the last
    /// phrase isn't taken for silence (`audioStart`).
    private func hearLastWords(_ samples: [Float]) async {
        guard phraseCount > 0, !phraseSpoke, let detector = speechDetector else { return }
        let from = max(lastCut, samples.count - Self.lastWordsSamples)
        guard samples.count - from >= SpeechDetector.window else { return }
        detector.reset()
        guard let probability = await detector.probability(of: Array(samples[from...])),
              !Task.isCancelled, probability >= Self.lastWordsThreshold else { return }
        phraseStart = from
        phraseSpoke = true
    }

    /// How much of the end of the recording `hearLastWords` looks at (3 s), and how sure it has to be.
    static let lastWordsSamples = 3 * 16_000
    static let lastWordsThreshold: Float = 0.3

    /// Where phrase `phrase`'s audio starts in the recording; for the phrase after the last cut one, the
    /// speech since that cut. nil when there is none.
    private func audioStart(ofPhrase phrase: Int, in samples: [Float]) -> Int? {
        let from = phrase < phraseCount ? phraseStarts[phrase]
            : phraseSpoke ? max(lastCut, phraseStart - Self.phraseLeadSamples) : nil
        return from.flatMap { $0 < samples.count ? $0 : nil }
    }

    /// The words after the last settled chunk, as heard: the rest of the phrase it split, then Whisper on
    /// the audio of the phrases after that. nil when there are none, or Whisper fails.
    private func textAfterChunks(_ ledger: DictationChunkLedger, samples: [Float], start: Start,
                                 plan: CleanupPlan) async -> String? {
        let rest = ledger.afterSettled(phrases: phraseWords)
        var parts = [rest.heard]
        if let from = audioStart(ofPhrase: rest.phrase, in: samples) {
            guard let heard = try? await whisper.transcribe(Array(samples[from...]), model: start.model,
                                                            prompt: plan.whisperPrompt) else { return nil }
            let words = DictationText.scrubTranscript(heard.text)
            if !DictationText.isEmptySpeech(words) { parts.append(words) }
        }
        let text = LiveWords.joined(parts)
        return text.isEmpty || DictationText.isEmptySpeech(text) ? nil : text
    }

    /// The tail-only end of a chunked dictation (Light and Standard, `DictationChunkLedger.endsWithTailOnly`):
    /// every settled chunk stays as cleaned; the words after the last one (the phrases' own Whisper texts,
    /// plus Whisper on just the audio no phrase text covers yet: a phrase still at Whisper at the stop,
    /// and the speech after the last cut) lose their fillers and are cleaned with the settled text as
    /// read-only context. nil when Whisper fails on those last words: the full final pass runs instead.
    private func tailOnlyEnd(_ tail: DictationChunkLedger.TailPlan, ledger: DictationChunkLedger,
                             samples: [Float], start: Start, plan: CleanupPlan, settings: HunchSettings,
                             log: inout DictationLog) async -> (text: String, isRaw: Bool, fullRaw: String)? {
        let dictation = settings.dictation
        let began = ContinuousClock.now
        log.chunksEarly = ledger.settled.count
        // The audio no phrase text covers: from the first phrase missing its text, or the speech since
        // the last cut (none when nothing was said after it).
        var heard = tail.heard
        if let from = audioStart(ofPhrase: tail.transcribeFrom, in: samples) {
            do {
                let transcript = try await whisper.transcribe(Array(samples[from...]), model: start.model,
                                                              prompt: plan.whisperPrompt)
                guard !Task.isCancelled else { return nil }
                log.language = transcript.language
                heard.append(DictationText.applyFixes(fixes.fixes, to: DictationText.scrubTranscript(transcript.text)).text)
            } catch {
                SuggestionCoordinator.perf("dictation final pass mode=tailOnly: Whisper failed "
                    + "(\(Self.describe(error))), running the full pass")
                return nil
            }
        } else if !tail.onlyUncutLeft {
            return nil  // no audio start for the missing phrase (never expected)
        }
        log.whisperMs = Self.ms(since: began)
        var tailRaw = LiveWords.joined(heard)
        if plan.traditional { tailRaw = HanScript.traditional(tailRaw) }
        let fullRaw = DictationChunks.join(ledger.settled.map(\.raw) + [tailRaw])
        log.raw = fullRaw
        lastRaw = fullRaw
        let tailStripped = DictationText.droppingFillers(tailRaw, language: spokenLanguage)
        // "Actually no, make that Tuesday" about a sentence already settled: the last chunks are cleaned again
        // with the tail, from Whisper's text.
        var kept = tail.kept
        var stripped = tailStripped
        let back = ledger.reachingBack(tail: [tailRaw])
        if let back {
            kept = back.kept
            stripped = DictationText.droppingFillers(DictationChunks.join(back.heard), language: spokenLanguage)
        }
        var cleanedTail = ""
        if stripped.isEmpty || DictationText.isEmptySpeech(stripped) || DictationText.isOnlyLayout(stripped) {
            log.outcome = "cleaned (chunks only)"
        } else {
            pill.show(.working("Cleaning up…"))
            var context = plan.context
            context.settledText = DictationChunks.readOnly(kept)
            log.contextTokens = Self.contextTokens(context)
            let cleanupStart = ContinuousClock.now
            let result = await cleanUp(stripped, preset: dictation.preset, shape: plan.chat.shape,
                                       chatStyle: plan.chat.style, context: context, policy: plan.policy,
                                       settings: settings, run: start.run)
            guard !Task.isCancelled else { return nil }
            log.cleanupMs = Self.ms(since: cleanupStart)
            switch result {
            case .cleaned(let cleaned, let via):
                cleanedTail = DictationText.keepingBreaks(plan.traditional ? HanScript.traditional(cleaned) : cleaned,
                                                          raw: stripped)
                log.outcome = "cleaned (\(via))"
            case .fellBack(let why):
                kept = tail.kept
                cleanedTail = tailStripped
                log.outcome = "cleaned chunks, tail as heard: \(why)"
            }
        }
        log.finalWords = DictationChunks.wordCount(tailRaw)
        log.finalMs = Self.ms(since: began)
        SuggestionCoordinator.perf("dictation final pass mode=tailOnly chunksEarly=\(ledger.settled.count) redone=\(ledger.settled.count - kept.count) "
            + "words=\(log.finalWords ?? 0) whisperMs=\(log.whisperMs ?? 0) cleanupMs=\(log.cleanupMs ?? 0) "
            + "totalMs=\(log.finalMs ?? 0) \(log.outcome)")
        return (DictationChunks.join(kept + [cleanedTail]), false, fullRaw)
    }

    // MARK: Conversation (experimental)

    /// One turn of a voice conversation: listens in the focused field until `silence` seconds of quiet
    /// after speech (or `noSpeech` seconds of nothing), then transcribes. While answering, words that
    /// aren't a command are cleaned up and inserted like a dictation.
    /// `silence` nil: no pause ends it, only the dictation shortcut (or Esc).
    func listenForConversation(phase: ConversationCommand.Phase, silence: Double?,
                               noSpeech: Double) async -> ConversationHeard {
        guard conversationWait == nil, start == nil, pipeline == nil, !recorder.isRecording else { return .failed }
        return await withCheckedContinuation { continuation in
            conversationWait = continuation
            conversationResult = .nothing
            if let silence, let detector = speechDetector {
                detector.reset()
                detectorTurn += 1
                resetLiveWords(open: phase == .answering)
                gateHearsVoice = true
                silenceGate = .probabilities(silence: silence, noSpeechTimeout: noSpeech)
            } else {
                gateHearsVoice = false
                silenceGate = silence.map { SilenceGate(silence: $0, noSpeechTimeout: noSpeech) }
            }
            begin(purpose: .conversation(phase))
            if start == nil, !recorder.isRecording { endConversationTurn(.failed) } else { watchForStall() }
        }
    }

    private func watchForStall() {
        stallWatch?.cancel()
        let turnStart = now()
        stallWatch = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, !Task.isCancelled, self.conversationWait != nil, self.recorder.isRecording,
                      case .conversation = self.start?.purpose else { return }
                guard let gate = self.silenceGate,
                      let verdict = gate.stalled(at: self.now(), turnStart: turnStart) else { continue }
                SuggestionCoordinator.perf("conversation listen end=stalled (\(verdict)) peak="
                    + String(format: "%.2f", gate.peak))
                self.silenceGate = nil
                if verdict == .finished { self.finish() } else { self.cancel(quiet: true) }
                return
            }
        }
    }

    /// Ends the conversation turn being listened for (no-op when there is none).
    func stopConversationListening() {
        guard conversationWait != nil else { return }
        if recorder.isRecording || pipeline != nil { cancel() } else { endConversationTurn(.cancelled) }
    }

    /// A new detector run: phrases start over (`open`: live words are typed this time).
    private func resetLiveWords(open: Bool) {
        detectorTurn += 1
        detectorIndex = 0
        detectorBusy = false
        phraseStart = 0
        phraseSpoke = false
        phraseQuietSince = nil
        previewChain = nil
        removePreview()
        liveInBox = false
        previewOpen = open
        phraseCount = 0
        phraseWords = [:]
        phraseLanguages = [:]
        roughWords = [:]
        lastTurnShowedWords = false
        phraseStarts = [:]
        lastCut = 0
        phrasePauses = [:]
        pauseAfter = nil
        endChunking()
    }

    /// Chunked cleanup stops for this run: a chunk at the model is cancelled (`cancel`, a new run).
    private func endChunking() {
        chunkTask?.cancel()
        chunkTask = nil
        livePlanTask?.cancel()
        livePlanTask = nil
        livePlan = nil
        chunking = false
        chunks = DictationChunkLedger()
        settleFade = false
        finalPass = false
    }

    /// Works out this run's cleanup inputs once (`livePlan`): the phrase passes' names hint and the
    /// chunks' cleanup context.
    private func startLivePlan() {
        guard let started = start else { return }
        livePlanTask?.cancel()
        livePlanTask = Task { [weak self] in
            guard let self else { return }
            let plan = await self.cleanupPlan(started, settings: self.settings())
            guard !Task.isCancelled, self.runs.isCurrent(started.run), self.start?.run == started.run else { return }
            self.livePlan = plan
            self.startChunkIfReady()
        }
    }

    /// The Whisper texts of the phrases heard so far, in order (Whisper works through them in order).
    private func heardPhrases() -> [String] {
        var out: [String] = []
        while let text = phraseWords[out.count] { out.append(text) }
        return out
    }

    /// Sends the next finished sentences to the cleanup model, when there are enough and none are
    /// there already (`DictationChunkLedger.take`).
    private func startChunkIfReady() {
        guard chunking, previewOpen, chunkTask == nil, recorder.isRecording, let start, start.purpose == .dictate,
              let plan = livePlan, plan.run == start.run else { return }
        guard let chunk = chunks.take(phrases: heardPhrases()) else { return }
        // A voice macro ("calculate …", an Ask model's name) needs the whole dictation: no chunks.
        if chunks.settled.isEmpty,
           voiceMacro(chunk.raw, start: start, policy: plan.policy, settings: settings()) != nil {
            chunks.drop()
            chunking = false
            return
        }
        chunkPhraseWhisperMs = 0
        renderPreview()
        chunkTask = Task { [weak self] in await self?.cleanChunk(chunk, plan: plan, start: start) }
    }

    /// Cleans one chunk with the read-only end of the settled text before it; settles it, or leaves its
    /// sentences for the next chunk or the final pass when the cleanup fails or drifts.
    private func cleanChunk(_ chunk: DictationChunkLedger.Chunk, plan: CleanupPlan, start: Start) async {
        let settings = settings()
        var context = plan.context
        context.settledText = DictationChunks.readOnly(chunks.settledTexts)
        let began = ContinuousClock.now
        // Phrase Whisper writes fillers as finished-looking bits the model leaves in: take them out first.
        let stripped = DictationText.droppingFillers(chunk.raw, language: spokenLanguage)
        let result = await cleanUp(stripped.isEmpty ? chunk.raw : stripped, preset: settings.dictation.preset,
                                   shape: plan.chat.shape, chatStyle: plan.chat.style, context: context,
                                   policy: plan.policy, settings: settings, run: start.run)
        // Stopped or cancelled meanwhile: `process` or `endChunking` took the chunk back.
        guard !Task.isCancelled, runs.isCurrent(start.run), chunks.inFlight == chunk else { return }
        let words = DictationChunks.wordCount(chunk.raw)
        var line = "dictation chunk \(chunks.settled.count + 1) words=\(words) "
            + "sentences=\(DictationChunks.sentenceCount(chunk.raw)) cleanupMs=\(Self.ms(since: began)) "
            + "phraseWhisperMsMeanwhile=\(chunkPhraseWhisperMs)"
        let settled: Bool
        switch result {
        case .cleaned(let cleaned, let via):
            // "New paragraph" at the chunk's edge: the break the cleanup made there was trimmed off.
            chunks.settle(DictationText.keepingBreaks(plan.traditional ? HanScript.traditional(cleaned) : cleaned,
                                                      raw: stripped))
            settleFade = true
            settled = true
            line += " settled via=\(via)"
        case .fellBack(let why):
            chunks.fail()
            settled = false
            line += " kept as heard: \(why)"
        }
        SuggestionCoordinator.perf(line)
        chunkTask = nil
        renderPreview()
        // A failed chunk waits for another sentence (`take`; `notePhrase` asks again), so it goes back with
        // more text instead of the same text right away, which would likely fail the same way.
        if settled { startChunkIfReady() }
    }

    /// Apple's rough words for this run, when the switch is on and it may run on this Mac.
    private func startRough(app: AppIdentity?) {
        guard settings().dictation.instantWords else { return }
        guard RoughRecognizer.authorization == .authorized else {
            if RoughRecognizer.authorization == .notDetermined {
                Task { _ = await RoughRecognizer.requestAuthorization() }
            }
            return
        }
        roughIndex = 0
        let turn = detectorTurn
        rough.onText = { [weak self] phrase, text in
            guard let self, self.previewOpen, self.detectorTurn == turn, self.phraseWords[phrase] == nil else { return }
            self.roughWords[phrase] = text
            self.renderPreview()
        }
        rough.begin(phrase: 0)
    }

    /// The mic level, for the indicator, and new audio for the pause detector: a conversation turn's
    /// end, and live words' phrases.
    private func micLevel(_ level: Float) {
        guard recorder.isRecording, let purpose = start?.purpose else { return }
        let conversing = if case .conversation = purpose { true } else { false }
        if conversing {
            conversationActivity?(.level(level))
            guard silenceGate != nil else { return }
            guard gateHearsVoice else { return conversationFeed(level) }
        } else {
            glow.setLevel(level)
            guard previewOpen else { return }
        }
        if previewOpen, rough.isRunning {
            let fresh = recorder.samples(from: roughIndex)
            roughIndex += fresh.count
            rough.append(fresh)
        }
        // Hand the new audio to Silero; its answer feeds the gate. One batch at a time.
        guard !detectorBusy, let detector = speechDetector else { return }
        let fresh = recorder.samples(from: detectorIndex)
        guard fresh.count >= SpeechDetector.window else { return }
        detectorIndex += fresh.count
        detectorBusy = true
        let turn = detectorTurn
        Task { @MainActor [weak self] in
            let probability = await detector.probability(of: fresh)
            guard let self, self.detectorTurn == turn else { return }
            self.detectorBusy = false
            if let probability {
                self.notePhrase(probability)
                if conversing { self.conversationFeed(probability) }
            }
        }
    }

    /// Feeds the turn's gate a mic level or a speech probability, and ends the turn when it says so.
    private func conversationFeed(_ value: Float) {
        guard recorder.isRecording, case .conversation = start?.purpose, var gate = silenceGate else { return }
        let verdict = gate.feed(level: value, at: now())
        silenceGate = gate
        guard verdict != .listening else { return }
        SuggestionCoordinator.perf("conversation listen end=\(verdict) peak=\(String(format: "%.2f", gate.peak)) "
            + "threshold=\(String(format: "%.2f", gate.effectiveThreshold)) by=\(gateHearsVoice ? "voice" : "level")")
        silenceGate = nil
        // Something louder than the room was heard even if it never added up to speech: let Whisper decide.
        if verdict == .finished || gate.peak >= gate.effectiveThreshold * 0.6 {
            finish()
        } else {
            cancel(quiet: true)
        }
    }

    /// Cuts a phrase at a short pause (or a dip in a long one) and has it typed into the box.
    private func notePhrase(_ probability: Float) {
        guard previewOpen, recorder.isRecording, let start, start.app != nil else { return }
        let t = now()
        if probability >= 0.5 {
            // Speech again: the pause after the last phrase is over.
            if let pause = pauseAfter {
                phrasePauses[pause.phrase] = t - pause.since
                pauseAfter = nil
            }
            phraseSpoke = true
            phraseQuietSince = nil
            return
        }
        guard phraseSpoke else {
            phraseStart = detectorIndex  // leading silence isn't part of the phrase
            return
        }
        let quiet = phraseQuietSince ?? t
        phraseQuietSince = quiet
        let long = detectorIndex - phraseStart >= Self.phraseMaxSamples
        guard t - quiet >= Self.phrasePause || long else { return }
        // From a little before the first speech: Silero answers late, and the first sound would be cut off.
        let from = max(lastCut, phraseStart - Self.phraseLeadSamples)
        let samples = Array(recorder.samples(from: from).prefix(detectorIndex - from))
        phraseStarts[phraseCount] = from
        lastCut = detectorIndex
        // Cut for length mid-speech: no pause to time.
        let paused = t - quiet >= Self.phrasePause
        pauseAfter = paused ? (phraseCount, quiet) : nil
        phraseStart = detectorIndex
        phraseSpoke = false
        phraseQuietSince = nil
        let model = start.model
        let index = phraseCount
        phraseCount += 1
        if rough.isRunning { rough.begin(phrase: phraseCount) }
        let previous = previewChain
        let turn = detectorTurn  // a phrase left from a cancelled run says nothing in the next one
        previewChain = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, self.previewOpen, self.detectorTurn == turn else { return }
            // The same names hint as the final pass (worked out once at the start).
            let began = ContinuousClock.now
            guard let heard = try? await self.whisper.transcribe(samples, model: model,
                                                                 prompt: self.livePlan?.whisperPrompt) else { return }
            guard self.previewOpen, self.detectorTurn == turn else { return }
            if self.chunkTask != nil { self.chunkPhraseWhisperMs += Self.ms(since: began) }
            let words = DictationText.applyFixes(self.fixes.fixes, to: DictationText.scrubTranscript(heard.text, keepsPhantoms: true)).text
                .trimmingCharacters(in: .whitespacesAndNewlines)
            self.phraseLanguages[index] = heard.language
            self.phraseWords[index] = words.isEmpty || DictationText.isEmptySpeech(words) ? "" : words
            self.renderPreview()
            self.startChunkIfReady()
        }
    }

    /// Shows the live words (`LiveWords.chunked`) where the newest read of the field puts them: after
    /// the caret while they fit on its line, else (and from then on, this run) in the box above the
    /// text box, after the field's text.
    private func renderPreview() {
        guard previewOpen else { return }
        drawPreview()
    }

    /// `renderPreview` without the check that live words are still coming in (the final pass's look).
    private func drawPreview() {
        let parts = LiveWords.chunked(speaking: phraseCount, whisper: phraseWords, rough: roughWords,
                                      ledger: chunks, final: finalPass)
        guard !parts.isEmpty else { return }
        let crossfade = settleFade
        settleFade = false
        // A read of another field (focus moved) doesn't count; the field doesn't change while dictating.
        let latest = coordinator.latestContext.flatMap { latest in
            let sameField = start?.context.map { $0.field == latest.context.field } ?? true
            return sameField ? latest : nil
        }
        if !liveInBox, let latest, showLiveGhost(parts.all, latest: latest) {
            lastTurnShowedWords = true
            return
        }
        liveInBox = true
        if liveGhostShown {
            liveGhost.hide()
            liveGhostShown = false
        }
        guard let geometry = latest?.geometry ?? start?.geometry else { return }
        let typed = latest?.context.before ?? start?.context?.before ?? ""
        liveBox.show(LiveWordsBubble.Content(typed: typed, settled: parts.settled, redo: parts.redo,
                                             cleaning: parts.cleaning, heard: parts.heard, rough: parts.rough),
                     geometry: geometry, crossfade: crossfade)
        lastTurnShowedWords = true
    }

    /// Draws `text` right after the caret, the way a suggestion there would be, when it all fits on
    /// the caret's line. False (nothing drawn) when it doesn't, or the caret's place isn't known well
    /// enough, or there's text after the caret on its line, or the text can't be measured.
    private func showLiveGhost(_ text: String, latest: (context: TextContext, geometry: CaretGeometry)) -> Bool {
        guard latest.geometry.quality >= .derived else { return false }
        let restOfLine = latest.context.after.prefix { $0 != "\n" && $0 != "\r" }
        guard restOfLine.allSatisfy(\.isWhitespace) else { return false }
        let shown = LiveWords.continuation(text, after: latest.context.before)
        let geometry = coordinator.effectGeometry(latest.geometry, context: latest.context)
        let presentation = coordinator.effectPresentation(shown, context: latest.context, geometry: geometry)
        liveGhost.appearance = settings().appearance
        guard let width = liveGhost.textWidth(shown, presentation) else { return false }
        let caret = geometry.caretRect
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: caret.midX, y: caret.midY)) })
            ?? NSScreen.main else { return false }
        let room = OverlayLayout.availableWidth(fromX: OverlayLayout.inlineX(caretRect: caret),
                                                visibleFrame: screen.visibleFrame,
                                                fieldFrame: geometry.fieldFrame, caretRect: caret)
        guard width <= room else { return false }
        liveGhost.present(presentation)
        liveGhostShown = true
        return true
    }

    /// Ends live words for this turn and waits for a phrase still being transcribed. The box stays up.
    private func closePreview() async {
        previewOpen = false
        rough.stop()
        let chain = previewChain
        previewChain = nil
        await chain?.value
    }

    /// The run is over with nothing to insert: the live words go now, and phrases still at Whisper are
    /// dropped (`detectorTurn`), so nothing of it reaches the next run.
    private func dropPreview() {
        previewOpen = false
        rough.stop()
        previewChain?.cancel()
        previewChain = nil
        detectorTurn += 1
        removePreview()
    }

    /// Takes the live words down, ghost and box, at once (a box already fading finishes its fade).
    private func removePreview() {
        if !liveBox.isFading { liveBox.hide() }
        if liveGhostShown {
            liveGhost.hide()
            liveGhostShown = false
        }
    }

    /// While the recording is transcribed and cleaned up: the shown live words dim, with a soft band
    /// sweeping through them (`ProcessingSweep`), a steady dim with Reduce Motion.
    private func pulsePreview() {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        // With settled chunks, only what is cleaned again sweeps: the words after the last chunk
        // (tail-only end), or the last chunk on (full final pass); settled lines stay solid.
        let span = LiveWordsBubble.PulseSpan.atStop(settledChunks: finalPass || tailOnlyStop,
                                                    tailOnly: tailOnlyStop && !finalPass)
        if liveBox.isVisible { liveBox.pulse(reduceMotion: reduceMotion, span: span) }
        if liveGhostShown { liveGhost.setPulse(true, reduceMotion: reduceMotion) }
    }

    /// The cleaned text is in the field under the live words: they fade out over it. Once only.
    private func fadeOutPreview() {
        if liveBox.isVisible || liveGhostShown { finishTiming?.mark(.fade, at: now()) }
        if liveBox.isVisible { liveBox.fadeOut(duration: Self.previewFade) }
        if liveGhostShown {
            liveGhost.fadeOut(duration: Self.previewFade)
            liveGhostShown = false
        }
    }

    /// How long the live words take to fade once the cleaned text shows in the field.
    static let previewFade: TimeInterval = 0.18
    /// Longest the live words wait over the field after the paste for a read showing the text.
    static let previewAfterPaste: Duration = .milliseconds(300)

    /// Regular dictation: the ridge along the field's box once the box is found (the pill steps aside
    /// for recording and working; its messages still show), following the box while the run lasts.
    private func startGlow(pid: pid_t, run: Int) {
        glowFollow?.cancel()
        let reader = ChatWindowReader(pid: pid, manual: false)
        glowFollow = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.runs.isCurrent(run), self.start?.run == run else { return }
                if let frame = await reader.boxFrame(), let screen = NSScreen.screens.first, !Task.isCancelled,
                   self.start?.run == run {
                    // Accessibility is top-left based; windows are bottom-left based on the primary screen.
                    let box = CGRect(x: frame.minX, y: screen.frame.height - frame.maxY,
                                     width: frame.width, height: frame.height)
                    if self.glow.state == nil {
                        self.pill.quietProgress = true
                        self.pill.hide()
                        self.glow.show(self.recorder.isRecording ? .listening : .typing, box: box)
                    } else {
                        self.glow.follow(box: box)
                    }
                }
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    private func endGlow() {
        coordinator.replies?.holdForVoice("dictation", false)
        glowFollow?.cancel()
        glowFollow = nil
        guard glow.state != nil else { return }
        glow.hide()
        pill.quietProgress = conversing
    }

    private func endConversationTurn(_ result: ConversationHeard) {
        silenceGate = nil
        stallWatch?.cancel()
        stallWatch = nil
        guard let wait = conversationWait else { return }
        conversationWait = nil
        wait.resume(returning: result)
    }

    // MARK: Voice macros

    /// The macro a dictation asks for (`VoiceMacro`), or nil. Same rules as typing it here: the app's
    /// macro kinds and triggers, Ask models usable here (on-Mac only where the app is local only), and
    /// none where Hunch is off or keeps nothing.
    private func voiceMacro(_ raw: String, start: Start, policy: AppPolicy, settings: HunchSettings) -> MacroMatch? {
        guard start.purpose == .dictate, !start.keepNothing, MacroGate.allows(settings: settings, policy: policy)
        else { return nil }
        var macros = settings.macros.effective(kinds: policy.macroKinds, triggers: policy.macroTriggers)
        // Local only: no lookup goes online (the same as typing; map links are built here).
        if LocalOnly.isOn(policy) {
            macros.currencyAllowed = false
            macros.gifsAllowed = false
            macros.synonymsAllowed = false
        }
        let models = PromptModel.usable(settings.directPrompts, localOnly: LocalOnly.isOn(policy))
        let environment = MacroEnvironment(clipboard: { nil },
                                           currencyRates: coordinator.voiceMacroRates(macros))
        return VoiceMacro.detect(raw, settings: macros, models: models, environment: environment)
    }

    /// Runs a voice macro: a result goes in at the caret like dictated text; an Ask opens the model's
    /// panel with the prompt. False = it couldn't run here (no readable field for an Ask), so the words
    /// are dictated instead.
    private func runVoiceMacro(_ match: MacroMatch, start: Start, policy: AppPolicy) async -> Bool {
        switch match.action {
        case .insert(let text, _):
            pill.show(.working(match.display.trimmingCharacters(in: .whitespaces)))
            lastInserted = nil
            removePreview()
            let inserted = await insert(text, start: start, chat: false, isDraft: false,
                                        learn: .decide(learnFromFixes: false, learnFromWriting: false,
                                                       appAllowsLearning: false, surface: nil, keepNothing: true))
            guard !Task.isCancelled else { return true }
            if inserted {
                pill.hide()
            } else {
                pill.show(.message("The text box changed: the result is on the clipboard", isProblem: true))
                pill.hide(after: 4)
            }
            return true
        case .ask(let model, let prompt):
            guard start.context != nil, voice.canAsk() else { return false }
            removePreview()
            coordinator.requestContextNow()
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return true }
            guard let latest = coordinator.latestContext, let origin = start.context,
                  latest.context.field.pid == origin.field.pid,
                  latest.context.field.elementHash == origin.field.elementHash else { return false }
            pill.hide()
            voice.ask(DirectPromptAsk(model: model, prompt: prompt, span: "", context: latest.context,
                                      geometry: latest.geometry, policy: policy))
            return true
        default:
            return false
        }
    }

    /// Ask models' names for speech-to-text to spell right (voice macros), where Ask works by voice here.
    private func askModelSpellings(start: Start, policy: AppPolicy, settings: HunchSettings) -> [String] {
        guard start.purpose == .dictate, !start.keepNothing, MacroGate.allows(settings: settings, policy: policy),
              MacroSettings.isUsableTrigger(settings.macros.effective(kinds: policy.macroKinds,
                                                                      triggers: policy.macroTriggers).trigger(for: .ask))
        else { return [] }
        return PromptModel.usable(settings.directPrompts, localOnly: LocalOnly.isOn(policy))
            .map(\.command).filter { !$0.isEmpty }
    }

    /// What a run's cleanup works with, as `process` and the chunks both use it: the place, the chat
    /// plan, spellings (also speech to text's names hint) and the cleanup's context.
    private struct CleanupPlan {
        var run: Int
        var policy: AppPolicy
        var chat: ChatPlan
        var traditional: Bool
        var spellings: [String]
        var context: DictationContext
        var whisperPrompt: String?
    }

    private func cleanupPlan(_ start: Start, settings: HunchSettings) async -> CleanupPlan {
        let sources = Self.contextSources(keepNothing: start.keepNothing)
        let (reference, policy, placeShape) = cleanupPlace(start)
        let chat = await chatPlan(start, shape: placeShape, reference: reference, policy: policy, settings: settings)
        let traditional = sources.languages && Self.prefersTraditional()
        let spellings = askModelSpellings(start: start, policy: policy, settings: settings)
            + (sources.learnedWords
               ? await learnedSpellings(for: start.context, learned: settings.learning.enabled) : [])
        let context = cleanupContext(start: start, reference: reference, spellings: spellings,
                                     traditional: traditional, settings: settings, policy: policy)
        return CleanupPlan(run: start.run, policy: policy, chat: chat, traditional: traditional,
                           spellings: spellings, context: context,
                           whisperPrompt: DictationFramer.whisperPrompt(
                               spellings: spellings, names: context.titleNames + context.screenNames,
                               traditionalChinese: traditional))
    }

    private enum CleanupResult {
        case cleaned(String, via: String)
        case fellBack(String)
    }

    /// The field's screen reference, the app's policy and the clean-up's shape, as `process` and
    /// `prefillCleanup` both use them. No readable field: the app's own settings still apply
    /// (local engine only, its shape).
    private func cleanupPlace(_ start: Start) -> (reference: (policy: AppPolicy, screen: String?)?, policy: AppPolicy, shape: WriteShape) {
        let reference = start.context.map { coordinator.dictationReference(context: $0) }
        let policy = reference?.policy ?? start.app.map { coordinator.dictationPolicy(bundleID: $0.bundleID) } ?? .default
        let shape = start.context.map {
            WriteShapeResolver.resolve(policy.writeShape, surface: $0.metadata.surface, urlHost: $0.urlHost,
                                       bundleID: $0.app.bundleID, isAIChatInput: $0.metadata.isAIChatInput)
        } ?? start.app.map {
            WriteShapeResolver.resolve(policy.writeShape, surface: .unknown, urlHost: nil, bundleID: $0.bundleID)
        } ?? .paragraph
        return (reference, policy, shape)
    }

    /// How a chat message is written: the user's chat style (`ChatHabits`) and, in a clearly casual
    /// conversation with "Use my chat shorthand" on, their shorthand (gated like suggestions,
    /// `ShorthandGate`). A conversation read as formal, or the Formal style picked, gets ordinary
    /// sentences (the paragraph shape). Where Hunch keeps nothing, or learning is off here, the casual
    /// default. Prefill and clean-up both use it, so the cached prompt matches.
    private struct ChatPlan {
        var shape: WriteShape
        var style: ChatStyle = .casual
        var shorthand: ShorthandProfile = .empty
    }

    private func chatPlan(_ start: Start, shape: WriteShape, reference: (policy: AppPolicy, screen: String?)?,
                          policy: AppPolicy, settings: HunchSettings) async -> ChatPlan {
        guard shape == .message, !start.keepNothing, let context = start.context else { return ChatPlan(shape: shape) }
        let (tone, styleID) = coordinator.dictationTone(context: context, screen: reference?.screen)
        guard ShorthandGate.countsTyping(threadTone: tone, pickedStyleID: styleID) else {
            return ChatPlan(shape: .paragraph)
        }
        guard settings.learning.enabled,
              CodeSurfaceRules.learningAllowed(policy: policy, surface: context.metadata.surface),
              let learning else { return ChatPlan(shape: shape) }
        let swaps = coordinator.dictationUsesShorthand(policy: policy, context: context)
            && ShorthandGate.suggestionsSwap(settingOn: true, isChat: true, threadTone: tone, pickedStyleID: styleID)
        return ChatPlan(shape: shape, style: await learning.chatStyle(),
                        shorthand: swaps ? await learning.shorthandProfile() : .empty)
    }

    private func cleanupContext(start: Start, reference: (policy: AppPolicy, screen: String?)?, spellings: [String], traditional: Bool,
                                settings: HunchSettings, policy: AppPolicy) -> DictationContext {
        buildContext(start: start, reference: start.keepNothing ? nil : reference?.screen,
                     spellings: spellings, traditional: traditional,
                     toggles: Self.contextSources(keepNothing: start.keepNothing),
                     settings: settings, policy: policy)
    }

    /// While the user speaks: the clean-up prompt up to the transcript, read into the local writer's
    /// own cache slot (`WritePrefilling`), so after the release the clean-up reads only the transcript
    /// and what follows. Same context as `process` builds; if it changes by then (a new screen
    /// read), the prompt reuse simply keeps less. Not for an endpoint, a base model or a voice
    /// instruction.
    private func prefillCleanup(_ start: Start) async {
        let settings = settings()
        let dictation = settings.dictation
        guard dictation.cleanupEnabled, start.purpose == .dictate else { return }
        // The same plan as the chunks and the final pass (`cleanupPlan`), so their prompts start alike.
        let plan = await cleanupPlan(start, settings: settings)
        let chat = plan.chat
        guard !Task.isCancelled, runs.isCurrent(start.run),
              let (writer, _, viaEndpoint) = pickWriter(useEndpoint: LocalOnly.endpointAllowed(plan.policy),
                                                        settings: settings),
              !viaEndpoint, let prefiller = writer as? any WritePrefilling else { return }
        let context = plan.context
        // The transcript isn't known yet; the prompt before it doesn't depend on it.
        let cleanup = DictationCleanup(transcript: " ", preset: dictation.preset, context: context,
                                       shape: chat.shape, chatStyle: chat.style)
        let request = WriteRequest(id: RequestID(1), mode: .polish, source: " ", shape: .paragraph,
                                   context: PromptInput(before: "", after: "", surface: context.surface ?? .unknown,
                                                        preferredLanguages: []),
                                   dictation: cleanup)
        await prefiller.prefill(request)
    }

    private func cleanUp(_ raw: String, preset: DictationPreset, shape: WriteShape, chatStyle: ChatStyle,
                         context: DictationContext, policy: AppPolicy, settings: HunchSettings,
                         run: Int) async -> CleanupResult {
        // A cancelled run's writer is no longer `self.writer`: leave the next run's alone.
        func setWriter(_ new: (any WriteGenerating)?) {
            if runs.isCurrent(run) { self.writer = new }
        }
        let request = DictationCleanup(transcript: raw, preset: preset, context: context, shape: shape,
                                       chatStyle: chatStyle)
        var useEndpoint = LocalOnly.endpointAllowed(policy)
        for _ in 0..<2 {
            guard let (writer, use, viaEndpoint) = pickWriter(useEndpoint: useEndpoint, settings: settings) else {
                return .fellBack("no instruct model")
            }
            setWriter(writer)
            let write = WriteRequest(id: RequestID(1), mode: .polish, source: raw, shape: .paragraph,
                                     context: PromptInput(before: "", after: "", surface: context.surface ?? .unknown,
                                                          preferredLanguages: []),
                                     dictation: request)
            do {
                let reply = try await withThrowingTaskGroup(of: String?.self) { group in
                    group.addTask { try await writer.write(write) { _ in } }
                    group.addTask {
                        try await Task.sleep(for: Self.cleanupTimeout)
                        return nil
                    }
                    defer { group.cancelAll() }
                    return try await group.next() ?? nil
                }
                setWriter(nil)
                guard let reply else {
                    writer.cancelWrites()
                    return .fellBack("timed out")
                }
                if viaEndpoint { router.noteSuccess(use) }
                // The field's text and the dictation's settled text are both context it must not copy.
                let reference = [context.textBefore, context.settledText].compactMap { $0 }
                switch DictationText.check(reply, transcript: raw,
                                           textBefore: reference.isEmpty ? nil : reference.joined(separator: " ")) {
                case .accept(let text): return .cleaned(text, via: viaEndpoint ? "endpoint" : "local")
                case .reject(let why): return .fellBack("rejected \(why.rawValue)")
                }
            } catch {
                setWriter(nil)
                if Task.isCancelled { return .fellBack("cancelled") }
                // The endpoint failed: skip it for a while and try the local model once.
                if viaEndpoint {
                    router.noteFailure(use)
                    useEndpoint = false
                    continue
                }
                return .fellBack("error")
            }
        }
        return .fellBack("error")
    }

    /// A short spoken summary of a long chat reply (voice conversation), from the on-device model only:
    /// nil when there is no instruct model, it fails, or it takes longer than `timeout`. Never logs text.
    func summarizeForSpeech(_ reply: String, timeout: Duration) async -> String? {
        guard let (writer, _, _) = pickWriter(useEndpoint: false, settings: settings()) else { return nil }
        var request = WriteRequest(id: RequestID(1), mode: .transform, source: reply, shape: .paragraph,
                                   context: PromptInput(before: "", after: "", surface: .unknown, preferredLanguages: []))
        request.instruction = SpokenSummary.instruction
        let write = request
        let text: String?? = try? await withThrowingTaskGroup(of: String?.self) { group in
            group.addTask { try await writer.write(write) { _ in } }
            group.addTask {
                try await Task.sleep(for: timeout)
                return nil
            }
            defer { group.cancelAll() }
            return try await group.next() ?? nil
        }
        guard let text = text ?? nil else {
            writer.cancelWrites()
            return nil
        }
        return text
    }

    /// Write for me's source: its endpoint when chosen and answering, else the Language Model (or the
    /// separate writing model). A base Language Model doesn't follow the rules well enough: none.
    private func pickWriter(useEndpoint: Bool, settings: HunchSettings)
        -> (any WriteGenerating, ModelUse, Bool)? {
        let use: ModelUse = settings.useWritingModel ? .writing : .autocomplete
        if useEndpoint, let endpoint = router.slot(use).available { return (endpoint, use, true) }
        if !settings.useWritingModel || models.writingModelIsLanguageModel {
            guard !models.languageModelIsBase else { return nil }
            let id = coordinator.currentRequestID
            return models.languageModelWriter(currentID: { id }).map { ($0, use, false) }
        }
        return models.instructWriter().map { ($0, use, false) }
    }

    // MARK: Context

    private func buildContext(start: Start, reference screen: String?, spellings: [String], traditional: Bool,
                              toggles: DictationContextToggles, settings: HunchSettings,
                              policy: AppPolicy) -> DictationContext {
        var context = DictationContext(spellings: spellings, traditionalChinese: traditional)
        let field = start.context
        if toggles.titleNames, let title = start.windowTitle {
            context.titleNames = DictationText.names(in: title, limit: 10)
        }
        if toggles.screenNames, let screen {
            context.screenNames = DictationText.names(in: screen, limit: 30)
            // Lowercase terms too ("kubectl", "csv"), as autocorrect keeps them (`ScreenWords`).
            if let isMisspelled = coordinator.isMisspelled {
                context.screenNames += DictationText.screenTerms(
                    in: screen, words: ScreenWords(text: screen, isMisspelled: isMisspelled),
                    names: context.screenNames, limit: 20)
            }
        }
        if toggles.textBefore, let field {
            let before = String(field.before.suffix(400))
            context.textBefore = SecretSanitizer.redact(before, surface: field.metadata.surface)
        }
        if toggles.appType, let field, !policy.omitSurfaceContext {
            context.surface = field.metadata.surface
            context.appName = field.app.localizedName
        }
        if toggles.languages {
            context.languages = Array(Locale.preferredLanguages.prefix(4))
        }
        if toggles.aboutMe, settings.usePersonalInfo, policy.personalInfoAllowed {
            let about = settings.aboutMe.trimmingCharacters(in: .whitespacesAndNewlines)
            context.aboutMe = about.isEmpty ? nil : String(about.prefix(300))
        }
        return context
    }

    /// The cleanup's context sources: the defaults, or fewer where Hunch keeps nothing.
    static func contextSources(keepNothing: Bool) -> DictationContextToggles {
        keepNothing ? keepNothingToggles(DictationContextToggles()) : DictationContextToggles()
    }

    /// Where Hunch keeps nothing, the cleanup gets no field, screen, title, app or About me
    /// context: only learned spellings and the user's languages.
    static func keepNothingToggles(_ toggles: DictationContextToggles) -> DictationContextToggles {
        var t = toggles
        t.titleNames = false
        t.screenNames = false
        t.textBefore = false
        t.appType = false
        t.aboutMe = false
        return t
    }

    /// Learned words and words added by hand that aren't blocked: words added by hand first, then
    /// those used in this app, then by strength. At most 60. With "Learn from my writing" off
    /// (`learned` false), only words added by hand.
    private func learnedSpellings(for context: TextContext?, learned: Bool) async -> [String] {
        guard let learning else { return [] }
        let appKey = context.flatMap { AppKey.make(bundleID: $0.app.bundleID, urlHost: $0.urlHost) }
        let entries = await learning.entries().filter {
            $0.status != .blocked && $0.text.count >= 2 && (learned || $0.origin == .manual)
        }
        // Words fixed in dictation rank by how often, how lately and where they were fixed.
        func score(_ e: LearnedWordInfo) -> Float {
            var s = e.strength + fixes.score(word: e.text, appKey: appKey)
            if e.origin == .manual { s += 10 }
            if e.origin == .dictation { s += 4 }
            if let appKey, e.apps.contains(where: { $0.key == appKey }) { s += 1 }
            return s
        }
        return entries.sorted { score($0) > score($1) }.prefix(60).map(\.text)
    }

    /// The user types Traditional Chinese: their keyboard or language list says so.
    static func prefersTraditional() -> Bool {
        if InputSourceScripts.shared.preferredHan == .traditional { return true }
        return Locale.preferredLanguages.contains {
            let l = $0.lowercased()
            return l.hasPrefix("zh-hant") || l.hasPrefix("zh-tw") || l.hasPrefix("zh-hk") || l.hasPrefix("zh-mo")
        }
    }

    /// The focused window's title, read directly (the suggestion setting for titles is separate).
    static func windowTitle(pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        var window: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &window) == .success,
              let window, CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
        var title: CFTypeRef?
        // swiftlint:disable:next force_cast
        guard AXUIElementCopyAttributeValue(window as! AXUIElement, kAXTitleAttribute as CFString, &title) == .success
        else { return nil }
        let text = (title as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return text?.isEmpty == false ? text : nil
    }

    // MARK: Insertion

    /// Pastes `text` at the caret of the field dictation started in. False (and the text on the
    /// clipboard) when focus moved to another field or the paste failed.
    /// `isDraft`: the text is the model's (a cleaned dictation), so learning skips the field while it is
    /// there; a macro result ("12") is not, and would match far too much.
    /// `raw`: the transcript went in without cleanup, so its sentence-start capital may come off
    /// mid-sentence (`names` keep theirs).
    private func insert(_ text: String, start: Start, chat: Bool, isDraft: Bool = true, raw: Bool = false,
                        names: Set<String> = [], learn: DictationLearning, effect: Bool = true,
                        landed: (() -> Void)? = nil) async -> Bool {
        insertsRunning += 1
        defer {
            insertsRunning -= 1
            // Cancelled while it was going in: `cancel`'s read came while the field was still held.
            if self.start == nil, insertsRunning == 0 { coordinator.requestFreshReadNow() }
        }
        guard let origin = start.context else {
            return await insertBlind(text, start: start)
        }
        let readAsked = ContinuousClock.now
        let read = await freshRead(of: origin.field, since: stoppedAt)
        finishTiming?.mark(.read, at: self.now())
        finishTiming?.readWaitMs = Self.ms(since: readAsked)
        finishTiming?.readWasFresh = read.wasFresh
        guard let latest = read.latest else {
            SuggestionCoordinator.perf("dictation insert: no read of the field, text on the clipboard")
            putOnClipboard(text)
            return false
        }
        let now = latest.context
        let reference = coordinator.dictationReference(context: now)
        let policy = reference.policy
        let screenNames = raw ? DictationText.names(in: reference.screen ?? "") : []
        let fitted = DictationText.fitted(text, after: now.before, following: now.after, raw: raw,
                                          names: names.union(screenNames))
        if effect { await playEffect(fitted, context: now, geometry: latest.geometry) }
        // The effect player is shared: a run that was cancelled or replaced by a newer dictation
        // leaves it to the newer one.
        let isCurrent = { [weak self] in self?.runs.isCurrent(start.run) ?? false }
        guard !Task.isCancelled else {
            if isCurrent() { effects.hideAll() }
            return false
        }
        let mode: InsertionMode = policy.insertion == .pasteMatchStyle ? .pasteMatchStyle : .paste
        let outcome = await inserter.insertHoldingClipboard(fitted, into: now.app, mode: mode,
                                                            chunkSize: policy.injectionChunkSize ?? 16,
                                                            workarounds: policy.insertionWorkarounds, holder: .dictation)
        if case .failed = outcome {
            if isCurrent() { effects.hideAll() }
            inserter.releaseClipboard(restore: true, holder: .dictation)
            putOnClipboard(text)
            return false
        }
        finishTiming?.mark(.paste, at: self.now())
        lastInserted = WriteForMeController.Dictated(text: fitted, field: now.field)
        // The ghost goes as the pasted text shows below; a host slow to report it gets a moment.
        if isCurrent() { effects.hideAll(after: Self.effectAfterPaste) }
        // Hold the clipboard until the field shows the text (a slow host pastes late). Esc or a new
        // dictation ends the wait: a cancelled sleep returns at once, so the loop would otherwise
        // spin on the main thread for the rest of the 3 s.
        // `landed`: once the field shows the text, or `previewAfterPaste` after the paste if it isn't
        // seen by then.
        let pasted = ContinuousClock.now
        var landedCalled = landed == nil
        let land = {
            guard !landedCalled else { return }
            landedCalled = true
            landed?()
        }
        defer { if isCurrent() { land() } }
        while ContinuousClock.now - pasted < .seconds(3), !Task.isCancelled, isCurrent() {
            if ContinuousClock.now - pasted >= Self.previewAfterPaste { land() }
            if let latest = coordinator.latestContext?.context, latest.capturedAt >= pasted,
               WriteRange.showsDraft(fitted, before: latest.before) {
                finishTiming?.mark(.seen, at: self.now())
                land()
                // The pasted text is in the field under the settled effect: take the effect down.
                effects.hideAll()
                inserter.releaseClipboard(restore: true, holder: .dictation)
                if isDraft { learning?.noteDraftInserted(field: latest.field, draft: fitted) }
                if learn.rules {
                    beginWatch(Watch(field: latest.field, inserted: fitted, chat: chat,
                                     appKey: AppKey.make(bundleID: latest.app.bundleID, urlHost: latest.urlHost),
                                     learnWords: learn.words))
                }
                return true
            }
            coordinator.requestContextNow()
            try? await Task.sleep(for: .milliseconds(40))
        }
        // Not seen (or no longer waited for): it may have gone in anyway; keep it on the clipboard to be safe.
        if isCurrent() { effects.hideAll() }
        inserter.releaseClipboard(restore: false, holder: .dictation)
        return true
    }

    /// A read of `field` taken after now (or after `since`: the stop, when the dictation's own paste is
    /// all that changes the field from then on), waiting up to `freshReadLimit` for one. A read since
    /// `since` that is already in is taken at once (`wasFresh`); otherwise one is asked for. A busy host
    /// can leave Accessibility unanswered for a moment, and the focus read then reports no field: that
    /// is waited out, not taken as the focus having moved (it once put a long dictation on the
    /// clipboard). Nil when the newest read is of another field, or none came in time.
    private func freshRead(of field: FieldID, since: ContinuousClock.Instant? = nil) async
        -> (latest: (context: TextContext, geometry: CaretGeometry)?, wasFresh: Bool) {
        let asked = ContinuousClock.now
        let floor = min(since ?? asked, asked)
        let deadline = asked + Self.freshReadLimit
        func ofField(_ latest: (context: TextContext, geometry: CaretGeometry)) -> (context: TextContext, geometry: CaretGeometry)? {
            latest.context.field.pid == field.pid && latest.context.field.elementHash == field.elementHash ? latest : nil
        }
        if since != nil, let latest = coordinator.latestContext, latest.context.capturedAt >= floor {
            return (ofField(latest), true)
        }
        coordinator.requestFreshReadNow()
        try? await Task.sleep(for: .milliseconds(60))
        while true {
            if let latest = coordinator.latestContext, latest.context.capturedAt >= floor {
                return (ofField(latest), false)
            }
            guard ContinuousClock.now < deadline, !Task.isCancelled else { break }
            coordinator.requestFreshReadNow()
            try? await Task.sleep(for: .milliseconds(100))
        }
        // No fresh read: the last one still counts when it is of this field (as before the wait).
        guard let latest = coordinator.latestContext else { return (nil, false) }
        return (ofField(latest), false)
    }

    /// The dictation's finish timing line (perf.log), once per stop.
    private func logFinish(dictated: Bool) {
        defer {
            finishTiming = nil
            stoppedAt = nil
        }
        guard dictated, var timing = finishTiming else { return }
        timing.mark(.done, at: now())
        SuggestionCoordinator.perf(timing.line)
    }

    /// Longest the insert waits for a read of the field (`freshRead`): longer than the focus reader's
    /// cool-down after a few Accessibility timeouts in a row.
    static let freshReadLimit: Duration = .seconds(4)

    /// Plays the pop-in on `text` at the caret, wrapped like the field, and waits until it settles
    /// (or a key or click cuts it short). Nothing plays with the effect off for dictation, None, or
    /// no trustworthy caret.
    private func playEffect(_ text: String, context: TextContext, geometry: CaretGeometry) async {
        let settings = settings()
        guard settings.effectsForDictation else { return }
        // A guessed caret is moved after the typed line when it was found on screen, as for
        // suggestions, or in an empty field to where the app's text was seen to start.
        let geometry = coordinator.effectGeometry(geometry, context: context)
        guard geometry.quality >= .derived else {
            SuggestionCoordinator.perf("dictation effect skipped: caret quality=\(geometry.quality) "
                + "field=\(geometry.fieldFrame != nil) before=\(context.before.count) after=\(context.after.count) "
                + "app=\(context.app.bundleID)")
            return
        }
        effects.appearance = settings.appearance
        let base = coordinator.effectPresentation(text, context: context, geometry: geometry)
        // Ends in the field's own text color, so the paste replaces it without a change.
        let color = geometry.font?.textColor.map {
            NSColor(srgbRed: $0.red, green: $0.green, blue: $0.blue, alpha: 1)
        } ?? NSColor.labelColor
        let (settle, _) = effects.playWrapped(text, base: base, color: color)
        SuggestionCoordinator.perf("dictation effect quality=\(geometry.quality) settleMs=\(Int(settle * 1000)) "
            + "app=\(context.app.bundleID)")
        guard settle > 0 else { return }
        effectInterrupted = false
        let monitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.effectInterrupted = true }
        }
        defer { monitor.map(NSEvent.removeMonitor) }
        let end = ContinuousClock.now + .milliseconds(Int(settle * 1000))
        while ContinuousClock.now < end, !effectInterrupted, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(15))
        }
        if effectInterrupted {
            SuggestionCoordinator.perf("dictation effect cut short by a key or click")
            effects.hideAll()
        }
    }

    /// Longest the dictation ghost stays after the paste when the field is slow to show the text.
    static let effectAfterPaste: TimeInterval = 0.3

    /// Dictation started where the field can't be read (Hunch is off there, a terminal that
    /// shows no text, a selection): pastes into the same app without reading the field, so nothing
    /// is read, watched or learned. The user's clipboard comes back after the paste.
    private func insertBlind(_ text: String, start: Start) async -> Bool {
        guard let app = start.app else {
            putOnClipboard(text)
            return false
        }
        coordinator.requestContextNow()
        try? await Task.sleep(for: .milliseconds(60))
        let front = NSWorkspace.shared.frontmostApplication
        let allowed = DictationBlindInsert.allowed(
            startPID: app.pid, frontPID: front?.processIdentifier,
            secureInput: SecureInputProbe.isSecureEventInputEnabled(),
            privacy: coordinator.dictationPrivacy(frontmostBundleID: front?.bundleIdentifier),
            onTextField: coordinator.focusIsOnTextField)
        guard allowed else {
            putOnClipboard(text)
            return false
        }
        let policy = coordinator.dictationPolicy(bundleID: app.bundleID)
        let mode: InsertionMode = policy.insertion == .pasteMatchStyle ? .pasteMatchStyle : .paste
        let outcome = await inserter.insert(text, into: app, mode: mode, chunkSize: policy.injectionChunkSize ?? 16,
                                            workarounds: policy.insertionWorkarounds)
        if case .failed = outcome {
            putOnClipboard(text)
            return false
        }
        return true
    }

    // MARK: Boost

    private func offerBoost(_ offer: WriteForMeController.Dictated) {
        boostOffer = offer
        // Next to the caret where the dictated text ends (the insert waited for a read showing it).
        let caret = coordinator.latestContext.flatMap { latest in
            latest.context.field.pid == offer.field.pid && latest.context.field.elementHash == offer.field.elementHash
                ? latest.geometry.caretRect : nil
        }
        pill.showBoost(near: caret, for: Self.boostSeconds) { [weak self] in
            guard let self, let offer = self.takeBoostOffer(hidePill: false) else { return }
            self.boost(offer)
        }
    }

    /// The Boost offer while the pill shows it, ending it. The Write for me shortcut uses it to
    /// polish what was just dictated.
    func takeBoostOffer(hidePill: Bool = true) -> WriteForMeController.Dictated? {
        defer { boostOffer = nil }
        guard let offer = boostOffer else { return nil }
        if hidePill {
            guard pill.isOfferingBoost else { return nil }
            pill.hide()
        }
        return offer
    }

    /// Typing, or a click anywhere but the pill, ends the Boost offer.
    func noteTyping(_ event: TypingEvent) {
        guard boostOffer != nil else { return }
        switch event {
        case .keyDown:
            endBoostOffer()
        case .mouseDown:
            if !pill.contains(NSEvent.mouseLocation) { endBoostOffer() }
        default:
            break
        }
    }

    /// Leaving the field ends the Boost offer.
    func noteFocus(_ event: FocusEvent) {
        guard let offer = boostOffer else { return }
        switch event {
        case .context(let context, _):
            if context.field.pid != offer.field.pid || context.field.elementHash != offer.field.elementHash {
                endBoostOffer()
            }
        case .focusLost:
            endBoostOffer()
        case .blocked:
            break
        }
    }

    private func endBoostOffer() {
        boostOffer = nil
        if pill.isOfferingBoost { pill.hide() }
    }

    private func putOnClipboard(_ text: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
    }

    /// "Paste last dictation" / "Paste last raw transcript" from the menu bar.
    func pasteLast(raw: Bool) {
        guard let text = raw ? lastRaw : lastText else { NSSound.beep(); return }
        Task {
            // The menu closes first and the app the user was in gets its focus back.
            try? await Task.sleep(for: .milliseconds(250))
            coordinator.requestContextNow()
            try? await Task.sleep(for: .milliseconds(60))
            guard let context = coordinator.latestContext?.context else {
                putOnClipboard(text)
                NSSound.beep()
                return
            }
            let outcome = await inserter.insert(DictationText.fitted(text, after: context.before,
                                                                     following: context.after), into: context.app,
                                                mode: .paste, chunkSize: 16)
            if case .failed = outcome { putOnClipboard(text) }
        }
    }

    // MARK: Learning from fixes

    /// Watches the field the text went into until the user leaves it, the text is gone (sent,
    /// deleted) or the time is up; then learns the fixes made inside it.
    private func beginWatch(_ new: Watch) {
        endWatch()
        watch = new
        watchTask = Task { [weak self] in
            let started = ContinuousClock.now
            while ContinuousClock.now - started < Self.watchLimit {
                try? await Task.sleep(for: .milliseconds(800))
                guard let self, !Task.isCancelled, let current = self.watch else { return }
                self.coordinator.requestContextNow()
                guard let now = self.coordinator.latestContext?.context, now.field.pid == current.field.pid,
                      now.field.elementHash == current.field.elementHash else { break }
                let text = now.before + now.selectedText + now.after
                guard case .present(let found) = DictationText.corrections(
                    inserted: current.inserted, field: text, chat: current.chat, isKnownWord: Self.isKnownWord)
                else { break }
                self.watch?.found = found
            }
            self?.endWatch()
        }
    }

    /// Stops watching and learns what was found.
    private func endWatch() {
        watchTask?.cancel()
        watchTask = nil
        guard let ended = watch else { return }
        watch = nil
        guard !ended.found.isEmpty else { return }
        Task { await learn(ended.found, appKey: ended.appKey, words: ended.learnWords) }
    }

    /// Keeps the fix rules; adds the words to the learned words only when `words` is true.
    private func learn(_ found: [DictationText.Correction], appKey: String?, words: Bool) async {
        // Without learned words, a fix with no rule keeps nothing, so it isn't shown as learned.
        let found = words ? found : found.filter { $0.rule != nil }
        guard !found.isEmpty else { return }
        var undo: [(wordID: String?, heard: String?)] = []
        let existing = words ? Set(await learning?.entries().map(\.id) ?? []) : []
        for correction in found {
            var wordID: String?
            if words, let id = try? await learning?.addFromDictation(correction.word), !existing.contains(id) {
                wordID = id
            }
            if let rule = correction.rule { fixes.record(heard: rule.heard, written: rule.written, appKey: appKey) }
            undo.append((wordID, correction.rule?.heard))
        }
        let learned = found.map(\.word).joined(separator: ", ")
        pill.show("Learned: \(learned)", button: "Undo", for: 6) { [weak self] in
            guard let self else { return }
            for item in undo {
                if let heard = item.heard { self.fixes.undo(heard: heard) }
                if let id = item.wordID { Task { try? await self.learning?.delete(id: id) } }
            }
        }
    }

    /// A correctly spelled word: a fix of it needs a neighbouring word for its rule, so the word
    /// itself is never replaced everywhere.
    static func isKnownWord(_ word: String) -> Bool {
        let checker = NSSpellChecker.shared
        let range = checker.checkSpelling(of: word, startingAt: 0, language: nil, wrap: false,
                                          inSpellDocumentWithTag: 0, wordCount: nil)
        return range.location == NSNotFound
    }

    // MARK: Helpers

    /// The chosen whisper model in the models folder, else the best one downloaded there.
    func speechModelURL() -> URL? {
        guard case .available(let folder) = models.snapshot.state else { return nil }
        let files = FileManager.default
        func url(_ name: String) -> URL? {
            let candidate = folder.appendingPathComponent(name)
            return files.fileExists(atPath: candidate.path) ? candidate : nil
        }
        if let chosen = settings().dictation.speechModel, let found = url(chosen) { return found }
        let preference = ["ggml-large-v3-turbo.bin", "ggml-large-v3.bin", "ggml-medium.bin", "ggml-small.bin",
                          "ggml-base.bin", "ggml-tiny.bin"]
        return preference.lazy.compactMap(url).first
    }

    private static func ms(since start: ContinuousClock.Instant) -> Int {
        let d = ContinuousClock.now - start
        return Int(d.components.seconds * 1000 + d.components.attoseconds / 1_000_000_000_000_000)
    }

    /// Rough token count of the context blocks (about 4 characters a token), for the test readout.
    private static func contextTokens(_ c: DictationContext) -> Int {
        let parts = c.spellings + c.titleNames + c.screenNames + c.languages
            + [c.textBefore, c.aboutMe, c.appName].compactMap { $0 }
        return parts.reduce(0) { $0 + ($1.utf8.count + 3) / 4 }
    }

    private static func describe(_ error: any Error) -> String {
        switch error {
        case TranscriptionError.modelMissing: "the speech model is missing"
        case TranscriptionError.loadFailed(let name): "couldn't load \(name)"
        case TranscriptionError.failed(let code): "whisper error \(code)"
        default: error.localizedDescription
        }
    }
}

/// The dictation log (Privacy & Data → Diagnostics → Saved logs): one line per dictation with the raw
/// and cleaned text, timings and which context sources the cleanup got. Written only with debug
/// logging on, never where Hunch keeps nothing.
struct DictationLog {
    var seconds: Double
    var model: String
    var toggles: DictationContextToggles
    var preset: String
    var whisperMs: Int?
    var cleanupMs: Int?
    var contextTokens: Int?
    var language: String?
    var raw: String?
    var cleaned: String?
    var outcome = ""
    var inserted = false
    var shape: String?
    /// Chunked cleanup: chunks cleaned while the user talked, and the final pass's size and time
    /// (Whisper and cleanup of the last chunk and the rest).
    var chunksEarly: Int?
    var finalWords: Int?
    var finalMs: Int?

    static var fileURL: URL { SavedLogKind.dictations.fileURL }

    func write() {
        let t = toggles
        let on = [("learnedWords", t.learnedWords), ("titleNames", t.titleNames), ("screenNames", t.screenNames),
                  ("textBefore", t.textBefore), ("appType", t.appType), ("languages", t.languages),
                  ("aboutMe", t.aboutMe)].filter(\.1).map(\.0)
        func value(_ x: Any?) -> Any { x ?? NSNull() }
        let object: [String: Any] = [
            "at": ISO8601DateFormatter().string(from: Date()), "audioSeconds": (seconds * 10).rounded() / 10,
            "model": model, "preset": preset, "context": on, "whisperMs": value(whisperMs),
            "cleanupMs": value(cleanupMs), "contextTokens": value(contextTokens), "language": value(language),
            "raw": value(raw), "cleaned": value(cleaned), "outcome": outcome, "inserted": inserted,
            "shape": value(shape), "chunksEarly": value(chunksEarly), "finalWords": value(finalWords),
            "finalMs": value(finalMs),
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        else { return }
        let url = Self.fileURL
        let files = FileManager.default
        try? files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Owner only: it holds what the user said. An older log made with default permissions is tightened.
        if files.fileExists(atPath: url.path) {
            try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } else {
            files.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data + Data("\n".utf8))
    }
}
