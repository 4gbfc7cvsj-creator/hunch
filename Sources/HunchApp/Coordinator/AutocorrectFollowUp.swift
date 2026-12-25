import CoreGraphics
import Foundation
import HunchCore
import HunchFocus
import HunchOverlay
import HunchHistory
import HunchText

/// Autocorrect beyond the fix shown for the word just typed (design §13):
/// - **Catch-up**: fixes that were shown and typed past wait in a short list (`MissedFixTracker`);
///   the catch-up shortcut fixes the newest one in place and leaves the caret where it was.
/// - **Fix automatically**: every finished word is looked at once (`UnsettledSpan`), also when no
///   read came right after it (fast typing, or while another fix went in); a misspelled one is fixed
///   at once, behind the caret if the user typed on. Backspace straight after restores it and counts
///   keeps the word in that field (`AutoFixUndo`). A clean rejection (undo or delete the fix and
///   keep the word, `FixRejectionWatch`) is learned: two and the word is never fixed again.
/// - **Ambiguous words** (Fix automatically): a word the system can only guess at ("fo") waits for
///   the next word; then the suggestion model scores the word as typed and each candidate with that
///   next word, and the clear winner replaces it. A close call goes to catch-up instead; the word as
///   typed winning, nothing happens.
/// - **Undo a fix later**: every fix made in the field (Tab, catch-up, automatic; every kind) is
///   kept until focus leaves it (`FixHistory`). The revert shortcut puts back what was typed for the
///   newest one, again for the one before; a faint line under each fixed word offers the same on a
///   click (`FixUnderlinePresenter`). Found again by its text; anything changed around it, nothing
///   happens.
///
/// Automatic fixes delete back to the word and type the fix and the rest again (`SpanFix`). A
/// catch-up fix is made by selecting the word, through Accessibility where the host takes it, else
/// with Left/Shift+Left, then typing the fix over the selection and putting the caret back.
/// Every change Hunch makes is announced once (`editApplied`) to what follows the field's text.
/// Every step that would change text is preceded by a check that the field holds exactly the text
/// expected; anything else does nothing. The user's key presses are held while text changes and
/// replayed afterwards. The decisions live in HunchText; this class only wires them to the host.
@MainActor
final class AutocorrectFollowUp {
    /// Why a checked Accessibility step did not happen.
    enum AXStepFailure: Error, Sendable, Equatable {
        /// The field holds other text than expected: do nothing.
        case textDiffers
        /// The host refused or ignored the selection (Electron, web areas): try the arrow keys.
        case refused
        /// Focus moved or a gate blocked.
        case gone
    }

    /// Host access, from the app delegate (focus tracker, keyboard monitor, inserter, overlay).
    struct Hooks {
        var setCatchUpWaiting: (Bool) -> Void = { _ in }
        /// On/off, the double-tap window in ms (0: the first Backspace undoes), and how many more
        /// quick presses may follow the undo (always 0 now: Backspace takes back one change).
        var armBackspaceUndo: (Bool, Int, Int) -> Void = { _, _, _ in }
        /// Whether Command+Z is Hunch's: it puts back the newest fix (the monitor ends it on any other key).
        var armCommandZUndo: (Bool) -> Void = { _ in }
        /// The taken Command+Z goes to the app after all (the undo couldn't run).
        var giveBackCommandZ: () -> Void = {}
        /// The taken Command+Z was Hunch's after all (its undo began changing the text): forgotten.
        /// Every taken press gets exactly one of this or `giveBackCommandZ`, oldest first.
        var commandZUsed: () -> Void = {}
        var holdKeys: () -> Void = {}
        var releaseHeldKeys: () -> Void = {}
        var isHoldingKeys: () -> Bool = { false }
        /// One direct read of the field (also when nothing changed since the last emitted one).
        var readNow: (FieldID) async -> TextContext? = { _ in nil }
        /// Checks `span` ends at the caret and selects its start `word`; the caret's UTF-16 offset.
        var selectBehindCaret: (FieldID, _ span: String, _ word: String) async -> Result<Int, AXStepFailure> = { _, _, _ in
            .failure(.refused)
        }
        /// Collapses the caret at an offset, checking the text before it; highlight bounds on success.
        var placeCaret: (FieldID, _ location: Int, _ expectedBefore: String, _ highlightBack: Int,
                         _ highlightLength: Int) async -> Result<CGRect?, AXStepFailure> = { _, _, _, _, _ in
            .failure(.refused)
        }
        var boundsBehindCaret: (FieldID, _ back: Int, _ length: Int) async -> Result<CGRect, BehindCaret.BoundsMiss> = { _, _, _ in
            .failure(.noBounds)
        }
        /// One key press, with Shift when asked (arrow-key selection).
        var pressKey: (UInt16, _ shift: Bool, AppIdentity) -> Bool = { _, _, _ in false }
        /// The pulse under words just changed (`FixPulse`), where the host gave their bounds.
        var pulse: ([CGRect], FixPulse.Tone) -> Void = { _, _ in }
        /// Whether the revert shortcut has a fix to put back (the keyboard monitor consumes it only then).
        var setRevertWaiting: (Bool) -> Void = { _ in }
        /// The faint lines under fixed words that can still be put back (empty: none).
        var showFixMarks: ([FixMark]) -> Void = { _ in }
        /// Moves the collapsed caret forward over text the host holds, checking the text before it.
        var moveCaretForward: (FieldID, _ forward: Int, _ expectedBefore: String) async -> Bool = { _, _, _ in false }
        /// Bounds of `word`, which starts `textToCaret` before the caret (Chromium: through text
        /// markers, checked to read as that text).
        var wordBounds: (FieldID, _ textToCaret: String, _ word: String) async -> Result<CGRect, BehindCaret.BoundsMiss> = { _, _, _ in
            .failure(.noBounds)
        }
        /// The part of the field that shows on screen.
        var visibleArea: (FieldID) async -> CGRect? = { _ in nil }
        /// A key reached the app: an open bubble closes (the marks stay).
        var dismissFixOffer: () -> Void = {}
        /// The bubble over an underlined word is open.
        var isOfferingFix: () -> Bool = { false }
    }

    let hooks: Hooks
    let inserter: any TextInserting
    let learning: LearningController?
    private let settings: () -> HunchSettings

    var missed = MissedFixTracker<FieldID>()
    /// Opt-in typing samples for the autocorrect eval (sees every read and every own edit).
    private lazy var samples = TypingSampleLog(isEnabled: { [settings] in settings().debugLogging })
    var undo = AutoFixUndo<FieldID>()
    /// Tells a deliberate rejection of the latest automatic fix from backspacing to rephrase.
    var rejections = FixRejectionWatch<FieldID>()
    /// Fixes the user deleted (anywhere in the field, instant or reread): typed back as they were, rejected.
    private var retypes = FixRetypeWatch<FieldID>()
    /// The words not looked at yet, and an ambiguous word waiting for the next one.
    var span = UnsettledSpan<FieldID>()
    /// Every fix made in the field the user is in, for putting one back later.
    var history = FixHistory<FieldID>()
    /// The words found wrong and left as typed, each with a dotted line (+Open).
    var openWords = FixHistory<FieldID>.openWords()
    /// The last delayed fix seen in the field, watched for a few seconds: logs when the field stops
    /// showing it other than by typing on (the host put the text back).
    private var watchedFix: (field: FieldID, before: String, at: ContinuousClock.Instant)?
    /// Work that changed the field is over: the coordinator handles the newest read it skipped
    /// meanwhile, if that read shows `expectedBefore` (nil: any read).
    var onFinished: ((_ expectedBefore: String?) -> Void)?
    /// A change to the field begins (keys held, reads skipped): the coordinator hides a visible
    /// ghost but keeps its accept keys, so a Tab pressed meanwhile isn't handed to the app.
    var onEditStarted: (() -> Void)?
    /// A fix moment for the new-app chip: +1 when Hunch changed the text (a word fix, a catch-up fix,
    /// a Tab fix, a whole reread), −1 when one is undone or put back.
    var onFixMoment: ((_ delta: Int, _ field: FieldID) -> Void)?
    /// A fix is being applied: the coordinator ignores reads meanwhile (the caret is moved around).
    var busy = false
    /// How sure fix-as-you-type is of a fix of a typed word to a replacement (the field's finder,
    /// `CorrectionFinder.confidence`), recorded with each automatic fix for the Strong pass.
    var fixConfidence: ((String, String) -> FixConfidence)?
    /// Strong: whether a fix (typed word, fix) is left for the reread at the pause; nil: none is.
    var waitsForReread: ((String, String) -> Bool)?
    var lastWaiting = false
    /// The faint lines under fixed words (`FixMarks`).
    lazy var marks = FixMarks(
        history: { [unowned self] in self.history }, openWords: { [unowned self] in self.openWords },
        visibleArea: hooks.visibleArea, busy: { [unowned self] in self.busy },
        readNow: hooks.readNow, wordBounds: hooks.wordBounds, boundsBehindCaret: hooks.boundsBehindCaret,
        show: hooks.showFixMarks)

    static let leftArrow: UInt16 = 123
    static let rightArrow: UInt16 = 124
    /// How long to wait for the host to show a step (a selection, typed text).
    static let stepWait: Duration = .milliseconds(450)
    static let pollInterval: Duration = .milliseconds(15)
    /// When the last own edit started typing: the pulse logs how long after it it was drawn.
    var typedAt: ContinuousClock.Instant?

    // Undo a fix later (+Revert)
    /// The fix whose menu is open, and the text it was found in: the menu takes the keyboard, and a
    /// host that reports a focus change meanwhile would otherwise lose the list.
    var menuSnapshot: (field: FieldID, fix: RecordedFix, home: String)?
    var revertWaiting = false

    // Whole-field rewrite (+Rewrite)
    /// The field's text before the caret as the last rewrite pass left it: sentences still the same
    /// aren't sent again.
    var rewriteChecked: (field: FieldID, before: String)?
    /// The text the last pass that went in left: not reread until the user types (one correction per pause).
    var settledReread = SettledReread<FieldID>()
    /// A pass is waiting for the model (reads go on as usual meanwhile).
    var rewriting = false
    /// A pause came while a pass was still working: the coordinator is asked to look again
    /// (`onPauseMissed`) when that pass ends without changing the field (a change brings a new read).
    var pauseMissed = false
    var onPauseMissed: (() -> Void)?
    /// The Strong pass running now, cancelled when focus leaves (`focusEnded`); `rewriteRun` tells a
    /// cancelled pass's cleanup from the current one's.
    var rewriteTask: Task<Void, Never>?
    var rewriteRun = 0
    /// The last pass that went in (`PassRecord`), for putting it all back at once (Control+Shift+Z).
    var lastPass: PassRecord?
    /// What the reread already changed in the focused field and what the host turned back
    /// (`RewriteEchoGuard`): no pass fights the host's smart quotes, dashes or capitals in a loop.
    var echoGuard: (field: FieldID, state: RewriteEchoGuard)?

    init(hooks: Hooks, inserter: any TextInserting, learning: LearningController?,
         settings: @escaping () -> HunchSettings) {
        self.hooks = hooks
        self.inserter = inserter
        self.learning = learning
        self.settings = settings
    }

    var catchUpOn: Bool { settings().bindings.catchUp != nil }
    var revertKeyOn: Bool { settings().bindings.revertFix != nil }
    /// "Fix it for me" here (`AppPolicy.mistakeAction`; the main switch is in its base,
    /// `HunchSettings.autocorrectBaseAction`).
    func fixesAutomatically(_ policy: AppPolicy) -> Bool { policy.autocorrectEnabled && policy.mistakeAction == .fix }
    /// "Underline it" here: nothing goes in by itself.
    func underlinesOnly(_ policy: AppPolicy) -> Bool { policy.autocorrectEnabled && policy.mistakeAction == .underline }
    /// Every word is looked at behind the caret, and Strong rereads: "Fix it for me" or "Underline it".
    func looksBehindCaret(_ policy: AppPolicy) -> Bool { fixesAutomatically(policy) || underlinesOnly(policy) }
    /// Words left as typed get a dotted line here.
    func marksOpenWords(_ policy: AppPolicy) -> Bool {
        underlinesOnly(policy) || fixesAutomatically(policy) && settings().autocorrectUnderlinesUnsure
    }

    // MARK: Coordinator events

    /// Before the learning controller sees a new field: entries of the old field leave now, so a
    /// pending skip is counted for the field it happened in. Also while a change is going in: a read
    /// of another field means focus moved, and waiting for the next read would credit the old
    /// field's rejections and kept fixes to the new one (review 5 U4).
    func preContext(_ context: TextContext) {
        samples.noteContext(context)
        // Left the field: the learning controller still has the old one.
        if let watched = retypes.watchedField, watched != context.field {
            for r in retypes.leave() { retypeRejected(r, field: nil) }
        }
        if let watched = rejections.watchedField, watched != context.field {
            if let word = rejections.leave() { fixRejected(word, field: nil) }
            reportKept()
        }
        if missed.trackedField != nil, missed.trackedField != context.field { countSkips(missed.reset()) }
    }

    /// Every read the coordinator handles. `skipped`: the word the skip tracker counted as typed past.
    func noteContext(_ context: TextContext, skipped: String?) {
        guard !busy else { return }
        watchDelayedFix(context)
        if undo.update(field: context.field, before: context.before) {
            // Double-tap: the typed-on text is gone again, so Backspace may undo once more.
            hooks.armBackspaceUndo(true, undoDoubleTapMs, 0)
            undoPublished = true
            Self.log("undo: re-armed")
        } else if !undo.isAlive {
            disarmUndo("by a read")
        }
        let historyChanged = history.update(field: context.field, before: context.before, after: context.after)
        // Fixes the user's edit reached into, then any of them typed back as they were (before the
        // newest fix's own watch, which then doesn't count it again).
        for fix in history.takeEditedAway() { retypes.edited(field: context.field, fix: fix) }
        noteCommandZRead(context)
        for r in retypes.update(field: context.field, before: context.before, after: context.after) {
            retypeRejected(r, field: context.field)
        }
        // The watch's own field: a word from another field's watch (it leaves on this read) is not
        // kept as typed here.
        let rejectionField = rejections.watchedField
        if let word = rejections.update(field: context.field, before: context.before) {
            if let fix = rejections.lastRejectedFix { retypes.cancel(original: word, replacement: fix) }
            fixRejected(word, field: rejectionField == context.field ? context.field : nil)
        }
        reportKept()
        let openChanged = openWords.update(field: context.field, before: context.before, after: context.after)
        _ = openWords.takeEditedAway()  // edited by the user: no longer Hunch's business
        marks.noteRead(context)
        if historyChanged || openChanged || !history.isEmpty || !openWords.isEmpty || marks.isShowing { marks.refresh(field: context.field) }
        publishRevertWaiting()
        countSkips(missed.update(field: context.field, before: context.before, skipped: skipped,
                                 deferSkips: catchUpOn))
        publishWaiting(field: context.field, before: context.before)
    }

    /// A fix is shown for the word just finished.
    func noteShown(_ context: TextContext, proposal: CorrectionProposal) {
        guard catchUpOn, Self.catchUpSurface(context.metadata.surface) else { return }
        missed.shown(field: context.field, before: context.before, word: proposal.misspelled,
                     replacement: proposal.replacement, trailingCount: proposal.trailing.count)
    }

    func noteEscaped() { missed.escaped() }
    func noteAccepted() { missed.accepted() }

    /// A key the taps let through reached the app: Backspace no longer undoes an automatic fix,
    /// except the first Backspace of a double-tap (the monitor keeps the undo armed for a second).
    func noteKeyDown(plainBackspace: Bool, isCharacter: Bool = false) {
        if undo.isArmed { Self.log("undo: key reported (backspace \(plainBackspace))") }
        hooks.dismissFixOffer()
        commandZKey(isCharacter: isCharacter)
        if undoDoubleTapMs > 0, undo.isAlive {
            // Double-tap: the first Backspace keeps the undo armed for a second one.
            if plainBackspace, undo.isArmed {
                undo.firstBackspace()
                if undo.isArmed { return }
            }
            // Any other key (or a late Backspace) pauses it; backspacing over the typed-on text
            // re-arms it (see `noteContext`). The monitor disarmed itself on the key.
            if undo.isAlive {
                if !undo.isSuspended { Self.log("undo: paused") }
                undo.suspend()
                undoPublished = false
                return
            }
        }
        undo.otherKey()
        undoPublished = false  // the monitor ends it on any key by itself
    }

    /// The double-tap window the undo was armed with (0: a single Backspace undoes).
    private var undoDoubleTapMs = 0

    private var undoPublished = false

    /// The reread the armed Backspace undo takes back (nil: it is an automatic word fix).
    var undoPass: PassRecord?

    /// A reread with more than one change: Backspace takes back only the change at the caret (its
    /// underline entry); the others stay, for Command+Z or the menu under each.
    var undoNearestOnly = false
    var undoNearestID: Int?

    func armBackspaceUndo(after what: String) {
        undoPass = nil
        undoNearestOnly = false
        undoNearestID = nil
        undoDoubleTapMs = max(0, settings().autocorrectUndoWindowMs)
        hooks.armBackspaceUndo(true, undoDoubleTapMs, 0)
        undoPublished = true
        Self.log("undo: armed after \(what) (double-tap \(undoDoubleTapMs) ms)")
    }

    // MARK: Command+Z

    /// Command+Z puts back Hunch's newest fix while the text is as Hunch's last change left it, or
    /// only typed on by a few characters past the newest fix (`CommandZWindow`: by position, never by
    /// time). Another key, a deletion, a new line, moving the caret, selecting or leaving the field
    /// ends it; each undo starts it again while fixes remain.
    var commandZ: (field: FieldID, window: CommandZWindow)?
    private var commandZPublished = false

    private func startCommandZ(field: FieldID, before: String) {
        commandZ = (field, CommandZWindow(home: before))
    }

    /// A key reached the app: a typed character keeps the window (the monitor keeps Command+Z armed
    /// for those too); anything else ends it.
    private func commandZKey(isCharacter: Bool) {
        guard var home = commandZ else { return }
        home.window.key(isCharacter: isCharacter)
        commandZ = home
        if let why = home.window.closed { endCommandZ(why.rawValue) }
    }

    /// A read (after `history` followed it): typed on keeps the window while the newest fix is in reach.
    private func noteCommandZRead(_ context: TextContext) {
        guard var home = commandZ else { return }
        if context.field != home.field { home.window.close(.moved) } else {
            home.window.read(before: context.before, selectionLength: context.selectionLength)
        }
        commandZ = home
        if let why = home.window.closed {
            endCommandZ(why.rawValue)
        } else if home.window.typedOn {
            let wasOn = commandZPublished
            publishCommandZ()
            if wasOn, !commandZPublished {
                Self.log("command-z: ended (newest fix out of reach)")
                commandZ = nil
            }
        }
    }

    func endCommandZ(_ why: String) {
        guard commandZ != nil else { return }
        commandZ = nil
        if commandZPublished { Self.log("command-z: ended (\(why))") }
        publishCommandZ()
    }

    func publishCommandZ() {
        var on = false
        if let home = commandZ, commandZOn {
            switch home.window.target(newest: history.entries.last, before: home.window.last) {
            case .newestMatching: on = !history.matching(field: home.field, before: home.window.home).isEmpty
            case .fix: on = history.trackedField == home.field
            case .none: on = false
            }
        }
        // On is always sent: the monitor ends it by itself on keys it never reports (an accept key).
        guard on || commandZPublished else { return }
        commandZPublished = on
        hooks.armCommandZUndo(on)
    }

    /// Command+Z is Hunch's where fixes go in by themselves: in general, or here (the newest one did).
    private var commandZOn: Bool { settings().autocorrectBaseAction == .fix || history.entries.last?.automatic == true }

    /// Command+Z presses consumed while another change was going in: each runs, in order, once that
    /// change is done (`finish`), before the held keys go out. Never dropped: the monitor keeps the
    /// press until it is given back or used.
    private var pendingCommandZ: [(field: FieldID?, app: AppIdentity?, policy: AppPolicy?)] = []

    /// Command+Z was consumed (the keyboard monitor is holding keys since): put back the newest fix.
    func undoFixStep(field: FieldID?, app: AppIdentity?, policy: AppPolicy?) {
        commandZPublished = false  // the monitor arms it again only when told
        Self.log("command-z: undo (busy \(busy))")
        if busy {
            // A fix is going in: rather than undo half of it, this press waits for it to finish.
            pendingCommandZ.append((field, app, policy))
            return
        }
        guard let home = commandZ, home.field == field else {
            // Not Hunch's to undo here: the app gets its Command+Z, in its place among the held keys.
            commandZ = nil
            commandZPublished = false
            hooks.giveBackCommandZ()
            if !runPendingCommandZ() { hooks.releaseHeldKeys() }
            return
        }
        // Ends here; the undo starts it again once in (so one that fails hands Command+Z back).
        commandZ = nil
        lastPass = nil  // taken back a change at a time now, not as a whole pass
        revert(id: nil, field: field, app: app, policy: policy, reach: home.window, giveBackIfUntouched: { [weak self] in
            self?.hooks.giveBackCommandZ()
        })
    }

    /// Runs the oldest Command+Z that waited for a change to finish. True when one ran: it releases
    /// the held keys itself (directly or through its own `finish`).
    func runPendingCommandZ() -> Bool {
        guard !busy, !pendingCommandZ.isEmpty else { return false }
        let next = pendingCommandZ.removeFirst()
        undoFixStep(field: next.field, app: next.app, policy: next.policy)
        return true
    }

    func disarmUndo(_ why: String = "") {
        guard undoPublished else { return }
        Self.log("undo: disarmed \(why)")
        undoPublished = false
        hooks.armBackspaceUndo(false, 0, 0)
    }

    /// Focus left the field, it was blocked, or secure input began: forget everything.
    func focusEnded() {
        samples.focusEnded()
        for r in retypes.leave() { retypeRejected(r, field: nil) }
        if let word = rejections.leave() { fixRejected(word, field: nil) }
        reportKept()
        choice?.task.cancel()
        choice = nil
        span.reset()
        countSkips(missed.reset())
        undo.reset()
        history.reset()
        openWords.reset()
        commandZ = nil
        publishCommandZ()
        rewriteChecked = nil
        settledReread.reset()
        lastPass = nil
        // A Strong pass still working (or stuck in its generation) stops: later passes must not wait on it.
        if rewriteTask != nil {
            rewriteTask?.cancel()
            rewriteTask = nil
            rewriteRun += 1
            rewriting = false
            pauseMissed = false
        }
        marks.clear()
        publishRevertWaiting()
        undoPublished = true
        disarmUndo()
        lastWaiting = false
        hooks.setCatchUpWaiting(false)
    }

    /// Dictation started: the model work under way stops, so no fix goes in while the field is held. What
    /// was fixed stays known (undo, marks), unlike `focusEnded`.
    func pauseForDictation() {
        choice?.task.cancel()
        choice = nil
        guard rewriteTask != nil else { return }
        rewriteTask?.cancel()
        rewriteTask = nil
        rewriteRun += 1
        rewriting = false
        pauseMissed = false
    }

    // MARK: Catch-up

    /// The catch-up shortcut was consumed (the keyboard monitor is holding keys since).
    func catchUp(field: FieldID?, app: AppIdentity?, policy: AppPolicy?) {
        // Already applying one: the press was held and comes back when that one is done.
        guard !busy else { return }
        guard let field, let app, let policy else {
            hooks.releaseHeldKeys()
            return
        }
        busy = true
        Task { @MainActor in
            defer { finish(field: field) }
            guard let fresh = await hooks.readNow(field), fresh.field == field, fresh.selectionLength == 0,
                  !fresh.hasMarkedText, Self.catchUpSurface(fresh.metadata.surface) else {
                Self.log("catch-up: no usable read")
                return
            }
            guard let entry = missed.newest(field: field, before: fresh.before) else {
                Self.log("catch-up: nothing matches the field")
                return
            }
            guard let plan = CatchUpPlan.make(entry, before: fresh.before) else {
                countSkips([missed.abandon(id: entry.id)].compactMap { $0 })
                Self.log("catch-up: text before the word changed")
                return
            }
            if await replaceBehindCaret(plan, fresh: fresh, app: app, policy: policy) {
                missed.applied(id: entry.id)
                history.record(field: field, beforeFix: fresh.before, original: plan.word,
                               replacement: plan.replacement, tail: plan.tail, automatic: false)
                editApplied(field: field, after: plan.fixedBefore(fresh.before), from: plan.span,
                            to: plan.replacement + plan.tail, missedDone: true, historyDone: true)
                // The skip counted only on leaving was never counted: this occurrence is a fix taken.
                learning?.noteCorrectionAccepted(entry.word)
                onFixMoment?(1, field)
            } else if let word = missed.abandon(id: entry.id) {
                countSkips([word])
            }
        }
    }

    // MARK: Fix automatically

    /// Fixes the word just finished instead of showing the fix (right at the caret, nothing typed on).
    /// Never in terminals, agent prompts in a terminal, shells or code (stage 5): there the fix is
    /// only shown, and Tab takes it. True when it took the context.
    func autoFix(_ context: TextContext, proposal: CorrectionProposal, policy: AppPolicy) -> Bool {
        guard fixesAutomatically(policy), Self.catchUpSurface(context.metadata.surface), !busy,
              !wasRestored(field: context.field, proposal: proposal) else { return false }
        let fix = SpanFix(before: context.before, word: proposal.misspelled, replacement: proposal.replacement,
                          tail: proposal.trailing)
        run(field: context.field, keepBack: fix.changedUTF16) { [self] in
            await applyFix(fix, field: context.field, app: context.app, policy: policy, typedOn: false)
        }
        return true
    }

    /// Backspace straight after an automatic fix (consumed by the keyboard monitor).
    func undoAutoFix(field: FieldID?, app: AppIdentity?, policy: AppPolicy?) {
        undoPublished = false  // the monitor used it up
        Self.log("undo: command (busy \(busy), armed \(undo.isArmed))")
        if busy, undoRunning, let field, let app, let policy {
            // A quick further press while the last stage is still typing: it runs right after.
            queuedUndo = (field, app, policy)
            return
        }
        guard let field, let app, let policy, !busy else {
            if let app { _ = hooks.pressKey(51, false, app) }  // pass the Backspace on
            return
        }
        busy = true
        undoRunning = true
        hooks.holdKeys()
        Task { @MainActor in
            defer {
                undoRunning = false
                finish(field: field)
                if let next = queuedUndo {
                    queuedUndo = nil
                    undoAutoFix(field: next.field, app: next.app, policy: next.policy)
                }
            }
            guard let fresh = await hooks.readNow(field), fresh.field == field, fresh.selectionLength == 0,
                  let plan = undo.backspace(field: field, before: fresh.before) else {
                // Can't tell the fix is still there: the Backspace does what it always does.
                _ = hooks.pressKey(51, false, app)
                return
            }
            let fixed = String(fresh.before.suffix(plan.deleteCount))
            guard stillHolding("undo") else {
                _ = hooks.pressKey(51, false, app)  // the Backspace does what it always does
                return
            }
            let restored = String(fresh.before.dropLast(plan.deleteCount)) + plan.text
            let nearestOnly = undoPass != nil && undoNearestOnly
            let nearestID = undoNearestID
            undoNearestOnly = false
            undoNearestID = nil
            // Not done (typing refused, or not seen): nothing is recorded as restored or rejected.
            guard let shown = await replaceTail(original: fresh.before, deleting: plan.deleteCount, typing: plan.text,
                                                expecting: restored, field: field, app: app, policy: policy,
                                                what: "undo") else { return }
            if nearestOnly, let id = nearestID {
                // The nearest change goes back on its own: its underline goes, the others follow the text.
                forgetFix(id: id, field: field)
                undoPass?.ids.remove(id)
            }
            editApplied(field: field, after: restored, from: fixed, to: plan.text,
                        historyDone: undoPass != nil && !nearestOnly)
            await highlight(field: field, back: plan.text.utf16.count, length: plan.word.utf16.count, tone: .putBack,
                            when: shown)
            if nearestOnly {
                // The rest of the reread stays (Command+Z or the menu under each takes it back).
                undo.reset()
                undoPass = nil
                rewriteChecked = (field, restored)
                Self.log("undo: nearest reread change put back")
            } else if let pass = undoPass {
                // A whole reread taken back: its words stay as typed here.
                for id in pass.ids { forgetFix(id: id, field: field) }
                rewriteChecked = (field, restored)
                undoPass = nil
                Self.log("undo: reread put back (\(pass.ids.count) changes)")
            } else if !UndoneFix.isCaseOnly(plan.text, fixed) {
                // Kept in this field; learned only once what follows shows a clean rejection. A fix of
                // capitals only is neither: capitals keep being fixed here (`UndoneFix`).
                for c in UndoneFix.changedWords(original: plan.word, replacement: fixed) {
                    restoredWords.insert(field: field, word: c.word)
                }
                rejections.undone(field: field, word: plan.word)
            }
            lastPass = nil  // a reread undone this way is gone
            onFixMoment?(-1, field)
        }
    }

    /// An undo is typing; a quick further undo press waits in `queuedUndo` until it is done.
    private var undoRunning = false
    private var queuedUndo: (field: FieldID, app: AppIdentity, policy: AppPolicy)?

    /// A reread's change put back: its words stay as typed in this field and its underline goes.
    private func forgetFix(id: Int, field: FieldID) {
        if let fix = history.entry(id: id) {
            for w in UndoneFix.keptWords(original: fix.original, replacement: fix.replacement) {
                restoredWords.insert(field: field, word: w)
            }
        }
        history.remove(id: id)
    }

    /// A clean rejection of an automatic fix: the word is not fixed again in this field (it may have
    /// just been typed again) and the learning controller hears it. `field` nil: focus is leaving.
    /// A fix over several words ("and nata" → "and that") counts for the words it changed ("nata").
    func fixRejected(_ word: String, field: FieldID?, fix: String? = nil) {
        Self.log("fix rejected cleanly")
        let fix = fix ?? rejections.lastRejectedFix
        var changed = fix.map { UndoneFix.changedWords(original: word, replacement: $0) } ?? []
        if changed.isEmpty { changed = [(word: word, fix: fix)] }
        for c in changed {
            if let field { restoredWords.insert(field: field, word: c.word) }
            learning?.noteFixRejected(c.word, fix: c.fix)
        }
    }

    /// A fix the user deleted and typed back as it was (`FixRetypeWatch`): rejected like an undo
    /// followed by typing on. An automatic one is learned from; one taken with Tab only stays as typed.
    private func retypeRejected(_ r: FixRetypeWatch<FieldID>.Rejection, field: FieldID?) {
        rejections.forgetKept(word: r.original, fix: r.replacement)
        rejections.cancel(word: r.original, fix: r.replacement)
        if r.automatic {
            Self.log("fix rejected: typed back as it was")
            fixRejected(r.original, field: field, fix: r.replacement)
        } else if let field {
            Self.log("taken fix typed back as it was")
            for c in UndoneFix.changedWords(original: r.original, replacement: r.replacement) {
                restoredWords.insert(field: field, word: c.word)
            }
        }
    }

    /// Fixes kept to the end of their field teach the personal slip list.
    private func reportKept() {
        for k in rejections.takeKept() { learning?.noteFixKept(word: k.word, fix: k.fix) }
    }

    /// Words restored with Backspace in this field are not fixed again there (like Escape).
    var restoredWords = RestoredWords()

    /// The words kept as typed in this field: restored, rejected, or typed back and waiting at the caret.
    func keptAsTyped(field: FieldID) -> Set<String> {
        restoredWords.all(field: field).union(retypes.pending(field: field))
    }

    /// The proposal would change a word kept as typed in this field again, also one inside a
    /// several-word span ("nata to" → "that to" after "nata" was put back).
    func wasRestored(field: FieldID, proposal: CorrectionProposal) -> Bool {
        UndoneFix.changesKept(original: proposal.misspelled, replacement: proposal.replacement,
                              kept: keptAsTyped(field: field))
    }

    // MARK: Ambiguous words

    /// Longest the model may take to choose; slower (busy, loading) counts as unavailable.
    static let scoreTimeout: Duration = .milliseconds(700)

    /// Fix automatically on fields read like a document: the next step for the words not looked at
    /// yet. A confident fix goes in at once (behind the caret when the user typed on); a waiting
    /// ambiguous word whose next word is finished is chosen by the model. True when it took the
    /// context. `checkWords` false settles new words without a look. `score` gets the text before the
    /// word and the continuations to compare (each candidate, then the next word); nil = no model.
    /// `settledThrough`: the start of the text that is a suggestion just taken (its words are left alone).
    func step(_ context: TextContext, policy: AppPolicy, checkWords: Bool, settledThrough: Int? = nil,
              finding: (String) -> CorrectionFinding?,
              alternatives: (_ typed: String, _ head: String, _ current: String) -> [String],
              score: @escaping @MainActor (_ head: String, _ continuations: [String]) async -> [Float]?) -> Bool {
        guard looksBehindCaret(policy), Self.catchUpSurface(context.metadata.surface) else { return false }
        guard !busy, choice == nil else { return false }
        let field = context.field
        let next = nextStep(context, policy: policy, checkWords: checkWords, settledThrough: settledThrough,
                            finding: finding, alternatives: alternatives)
        switch next {
        case nil:
            return false
        case .fix(let fix)?:
            run(field: field, keepBack: fix.changedUTF16) { [self] in
                await applyFix(fix, field: field, app: context.app, policy: policy, typedOn: true)
            }
        case .choose(let trigger)?:
            startChoice(trigger, field: field, app: context.app, policy: policy, score: score)
        }
        return true
    }

    /// The model is choosing for waiting words: the user's keys go on to the app meanwhile (nothing
    /// is held); the coordinator leaves reads for later, so no suggestion request supersedes the
    /// scoring. The pick then goes in like any fix typed past (`applyFix`, `typedOn`).
    var choice: (field: FieldID, task: Task<JointChoice.Resolution, Never>)?
    var isChoosing: Bool { choice != nil }

    private func startChoice(_ trigger: StretchTrigger, field: FieldID, app: AppIdentity, policy: AppPolicy,
                             score: @escaping @MainActor (_ head: String, _ continuations: [String]) async -> [Float]?) {
        // The keys go on to the app meanwhile: the lines before the waiting words stay.
        marks.clear(keepBack: trigger.before.hasPrefix(trigger.head)
                    ? trigger.before.utf16.count - trigger.head.utf16.count : nil)
        let task = Task { @MainActor [self] in
            await choose(trigger, field: field, applies: fixesAutomatically(policy), score: score)
        }
        choice = (field, task)
        Task { @MainActor [self] in
            let made = await task.value
            var fix = made.fix
            if let made = fix, waitsForReread?(made.word, made.replacement) == true {
                Self.log("ambiguous words: unsure pick, left for the reread")
                fix = nil
            }
            // Focus left meanwhile: the choice was dropped.
            guard let c = choice, c.task == task else { return }
            choice = nil
            // Before the fix goes in: these follow it like any earlier word.
            if marksOpenWords(policy) { note(made.open, field: field, before: trigger.before) }
            if let fix, !busy {
                run(field: field, keepBack: fix.changedUTF16) { [self] in
                    await applyFix(fix, field: field, app: app, policy: policy, typedOn: true)
                }
            } else {
                if fix != nil { Self.log("ambiguous words: another edit ran meanwhile, pick dropped") }
                onFinished?(nil)
            }
        }
    }

    /// Runs one change to the field: keys held meanwhile, reads ignored; afterwards the coordinator
    /// handles the newest read it skipped (`body` returns the text expected before the caret then).
    /// `keepBack`: the edit changes only the last that many UTF-16 units before the caret (when the
    /// change was decided): the lines under earlier fixed words stay up meanwhile.
    func run(field: FieldID, keepBack: Int? = nil, _ body: @escaping @MainActor () async -> String?) {
        busy = true
        marks.clear(keepBack: keepBack)
        hooks.holdKeys()
        onEditStarted?()
        Task { @MainActor in
            var expected: String?
            defer {
                finish(field: field)
                onFinished?(expected)
            }
            expected = await body()
        }
    }

    /// The model chooses for the waiting words together (each as typed or one of its candidates,
    /// with the word after them); the fixes go in as one edit at the caret (`JointChoice`).
    private func choose(_ trigger: StretchTrigger, field: FieldID, applies: Bool,
                        score: @escaping @MainActor (_ head: String, _ continuations: [String]) async -> [Float]?) async -> JointChoice.Resolution {
        let combos = JointChoice.combos(trigger.slots)
        let continuations = combos.map { JointChoice.continuation($0, trigger) }
        let scores = await Self.withTimeout(Self.scoreTimeout) { await score(trigger.head, continuations) }
        let resolution = JointChoice.resolve(trigger, combos: combos, scores: scores, applies: applies)
        Self.log("ambiguous words (\(trigger.slots.count), \(combos.count) scored): "
                 + resolution.choices.map(Self.describe).joined(separator: ", ")
                 + (scores == nil ? " (model unavailable)" : ""))
        if resolution.fix == nil, let offer = resolution.offer, !Task.isCancelled {
            offerForCatchUp(field: field, before: trigger.before, word: offer.word, pick: offer.pick, span: offer.span)
        }
        return resolution
    }

    /// Replaces the word and what follows it at the caret (deletes back to the word, types the fix and
    /// the rest again), the way that works in every host; selecting behind the caret is unreliable in
    /// Chromium editors. The user may have typed on since the fix was decided (`typedOn` allows it).
    /// Arms Backspace to restore the word. The text before the caret afterwards, or nil.
    @discardableResult
    private func applyFix(_ fix: SpanFix, field: FieldID, app: AppIdentity, policy: AppPolicy,
                          typedOn: Bool) async -> String? {
        guard let fresh = await holdAndRead(field) else {
            Self.log("fix: no usable read")
            return nil
        }
        guard let edit = fix.edit(now: fresh.before), typedOn || edit.tail == fix.tail else {
            Self.log("fix: text after the word doesn't match")
            return nil
        }
        // Return (or Send) approves the text as shown: a fix never reaches back over a line break.
        guard !edit.tail.contains(where: \.isNewline) else {
            Self.log("fix: a line break was typed after the word, left as typed")
            return nil
        }
        guard stillHolding("fix") else { return nil }
        guard let shown = await replaceTail(original: fresh.before, deleting: edit.original.count, typing: edit.fixed,
                                            expecting: edit.after, field: field, app: app, policy: policy,
                                            what: "fix") else { return nil }
        let typedOnCount = edit.tail.count - fix.tail.count
        Self.log("fix: applied (deleted \(edit.original.count), typed \(edit.fixed.count), typed on \(typedOnCount))")
        watchedFix = (field, shown.before, .now)
        history.record(field: field, beforeFix: fresh.before, original: fix.word, replacement: fix.replacement,
                       tail: edit.tail, automatic: true, confidence: fixConfidence?(fix.word, fix.replacement))
        editApplied(field: field, after: edit.after, from: edit.original, to: edit.fixed, historyDone: true)
        onFixMoment?(1, field)
        rejections.fixApplied(field: field, beforeFix: fresh.before, word: fix.word, fix: fix.replacement,
                              trailing: edit.tail)
        if FixHistory<FieldID>.fixAtCaret(textAfterFix: edit.tail) {
            undo.applied(field: field, beforeFix: fresh.before, original: fix.word, fix: fix.replacement,
                         trailing: edit.tail)
            armBackspaceUndo(after: "fix")
        } else {
            // Typed on past it: Backspace is for the new word (Command+Z still reaches the fix).
            undo.reset()
            disarmUndo("fix behind the caret")
        }
        await highlight(field: field, back: edit.fixed.utf16.count, length: fix.replacement.utf16.count, tone: .fixed,
                        when: shown)
        return edit.after
    }

    /// Hunch changed the end of the text before the caret: everything that follows the field's
    /// text hears it once (catch-up entries, the unsettled words, typing samples).
    func editApplied(field: FieldID, after: String, from: String, to: String, missedDone: Bool = false,
                     historyDone: Bool = false, openDone: Bool = false) {
        let before = String(after.dropLast(to.count)) + from
        settledReread.ownEdit(field: field, before: before, after: after)
        if !openDone, from != to {
            openWords.edited(field: field, before: before, from: from, to: to)
        }
        if !missedDone { missed.rewriteEnd(from: from, to: to) }
        span.rewriteEnd(from: from, to: to)
        if !historyDone { history.rewriteEnd(from: from, to: to) }
        samples.ownEdit(field: field, after: after, from: from, to: to)
        startCommandZ(field: field, before: after)
    }

    /// Logs when a delayed fix seen in the field is gone again within 3 s without the user editing
    /// before it (no text logged).
    private func watchDelayedFix(_ context: TextContext) {
        guard let w = watchedFix else { return }
        if w.field != context.field || ContinuousClock.now - w.at > .seconds(3) { watchedFix = nil; return }
        if context.before == w.before { return }
        if let more = MissedFixTracker<FieldID>.appended(from: w.before, to: context.before) {
            watchedFix = (w.field, w.before + more, w.at)
            return
        }
        let shrunk = w.before.count - context.before.count
        Self.log("ambiguous word: field changed after the fix (length \(w.before.count) → \(context.before.count), "
                 + "\(shrunk > 0 && w.before.hasPrefix(context.before) ? "backspaced" : "rewritten"))")
        watchedFix = nil
    }

    /// The model's pick, not applied: the catch-up shortcut can apply it while the text still matches.
    private func offerForCatchUp(field: FieldID, before: String, word: String, pick: String, span: String) {
        guard catchUpOn else { return }
        missed.offer(field: field, before: before, word: word, replacement: pick, span: span)
    }

    /// `body`'s answer, or nil when it takes longer than `limit` (the body is cancelled).
    static func withTimeout<T: Sendable>(_ limit: Duration,
                                         _ body: @escaping @MainActor () async -> T?) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { await body() }
            group.addTask {
                try? await Task.sleep(for: limit)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private static func describe(_ choice: TypoChoice) -> String {
        switch choice {
        case .fix: "fixed"
        case .unsure: "offered (close call)"
        case .keep: "kept as typed"
        }
    }

}

/// Words restored with Backspace after an automatic fix, for the field they were restored in.
struct RestoredWords {
    private var field: FieldID?
    private var words: Set<String> = []

    mutating func insert(field: FieldID, word: String) {
        if self.field != field { self.field = field; words = [] }
        words.insert(word.lowercased())
    }

    func all(field: FieldID) -> Set<String> { self.field == field ? words : [] }
}
