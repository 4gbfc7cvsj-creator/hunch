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

/// MainActor shell around the pure `SuggestionSession` (design §3 request lifecycle): it feeds
/// focus/typing events in and executes the resulting commands (present/hide, arbiter snapshots,
/// serialized inserts, debounced engine requests). It owns the timers and tasks; all decisions
/// live in the session.
@MainActor
final class SuggestionCoordinator {
    let engine: (AppPolicy) -> (any CompletionEngine)?
    let keyboard: any KeyboardMonitoring
    let arbiter: any AcceptanceArbitrating
    let presenter: any GhostPresenting
    private let modeChooser: any GhostModeChoosing
    let inserter: any TextInserting
    private let policies: any AppPolicyResolving
    let settings: () -> HunchSettings
    lazy var evalCapture = EvalCaptureRecorder(isEnabled: { [settings] in settings().debugLogging })
    /// Live acceptance log, on with debug logging.
    lazy var outcomes: OutcomeLog = {
        let log = OutcomeLog(isEnabled: { [settings] in settings().debugLogging }, settings: settings)
        TypingSampleLog.fixReport = { [weak log] report, app, surface in log?.noteFixes(report, app: app, surface: surface) }
        return log
    }()
    private let noteTyping: () -> Void
    private let setEditableFocus: (Bool) -> Void
    let screen: ScreenContextController?
    let requestFreshContext: () -> Void
    /// A read of the focused field delivered even when it is unchanged (`requestFreshReadNow`).
    let requestForcedContext: () -> Void
    let learning: LearningController?
    let clipboard: ClipboardContextController?
    private let inputMethodKind: () -> InputMethodKind

    /// Input-method composition guess (hosts that don't mark composing text). Only live while an
    /// input method is the current keyboard.
    private var composition = CompositionTracker()
    /// An Escape-cancel / retype / accept sequence is running; contexts don't reach the session
    /// meanwhile (the cancelled composition would look like the user deleting the ghost's anchor).
    private var compositionBusy = false
    private var queuedAccepts: [AcceptAction] = []
    private var publishedTabBlock = false
    private var insertVerifier: Task<Void, Never>?
    private var insertReadBack = InsertReadBack()
    /// The monitor holds the keys typed since an accept, until its text is posted.
    private var acceptHoldsKeys = false
    /// Emoji, fixes and macros taken with the accept key that are still going in.
    private var replacementInserts = 0
    /// How long to wait for the field to show the composition gone after the Escape press. Zhuyin
    /// finalizes (rather than drops) the composition on Escape, so usually nothing changes and the
    /// accept goes ahead once this short wait is over.
    static let compositionCancelTimeout: Duration = .milliseconds(150)
    /// How a composition is finished before an accept: true = switch to the plain keyboard layout
    /// and back (silent, no key reaches the app); false = press Escape (Zhuyin finalizes on it, but
    /// the app then plays its alert sound). Switching is OFF: tried 2026-10-12, it left Zhuyin stuck
    /// typing English while its menu bar icon still showed Zhuyin (Caps Lock didn't recover it).
    static let commitCompositionBySwitchingInputSource = false
    /// How long to wait for an inserted suggestion to show up in the field.
    static let insertVerifyTimeout: Duration = .milliseconds(800)
    /// How long to wait after that for one more read, before an insert counts as lost.
    static let insertLostReadTimeout: Duration = .milliseconds(300)

    /// Replacement mode (emoji triggers and autocorrect): the text just before the caret should be
    /// replaced rather than continued. Shown and accepted outside the model session; Tab deletes
    /// `deleteCount` characters and types `replacement`.
    struct ReplacementGhost {
        let field: FieldID
        let app: AppIdentity
        let urlHost: String?
        let before: String
        let deleteCount: Int
        let replacement: String
        /// What the ghost shows (the emoji, or the corrected word).
        var display: String
        /// Host text to strike through (autocorrect), nil for emoji.
        let struckText: String?
        var geometry: CaretGeometry
        /// A direct prompt: Tab sends it instead of inserting `replacement`.
        var directPrompt: DirectPromptAsk? = nil
        /// A macro: after inserting, move the caret back this many characters (a snippet's `{cursor}`).
        var caretBack = 0
        /// A macro's ghost (not an emoji): its text may span lines, so it goes in by pasting.
        var isMacro = false
        /// GIF search's ghost: the grid under the caret holds the choice; `deleteCount` is the typed
        /// `/gif query`.
        var isGIF = false
        /// Synonyms or antonyms (`/syn happy`): the word list under the caret holds the choice.
        var isWords = false
        /// An online lookup's first-use question (currency): Tab allows it, Esc turns it off.
        var lookupConsent: OnlineLookup? = nil
        /// A currency query while the first rates are fetched: Tab does nothing yet.
        var waitsForRates = false
    }
    var emojiGhost: ReplacementGhost?
    /// The pick list under the caret (`:` emoji search, `/` macro names; job 130): one ghost per row,
    /// the highlighted one is `emojiGhost`. Up/Down move it, Tab takes it, Esc closes.
    struct PickList {
        var rows: [PickRow]
        var ghosts: [ReplacementGhost]
        var selected = 0
        let caretAtLineEnd: Bool
    }
    var pickList: PickList?
    /// GIF search (`/gif cats`): the grid under the caret and what went out to KLIPY.
    lazy var gifSearch: GIFSearchController = {
        let controller = GIFSearchController(consent: { [settings] in settings().macros.gifsAllowed })
        controller.onChange = { [weak self] in self?.redrawGIF() }
        controller.panel.onPick = { [weak self] index in self?.pickGIF(at: index) }
        return controller
    }()
    /// The user answered GIF search's first-use question (Tab: allow; Esc: not now). Saves the setting.
    var onGIFConsent: ((Bool) -> Void)?
    /// Synonyms and antonyms (`/syn happy`): the word list under the caret and what went to Datamuse.
    lazy var wordLookup: WordLookupController = {
        let controller = WordLookupController(consent: { [settings] in settings().macros.synonymsAllowed })
        controller.onChange = { [weak self] in self?.redrawGIF() }
        controller.panel.onPick = { [weak self] index in self?.pickGIF(at: index) }
        return controller
    }()
    /// Exchange rates for currency in unit conversion (cached on disk, fetched once a day when allowed).
    lazy var currencyRates: CurrencyRatesStore = {
        let store = CurrencyRatesStore()
        // New rates: a result on screen from older ones is worked out again too (a GIF or word list keeps its picker).
        store.onChange = { [weak self] in
            guard let self else { return }
            let shownResult = self.emojiGhost.map { $0.isMacro && !$0.isGIF && !$0.isWords } ?? false
            self.rerunWaitingMacro(force: shownResult)
        }
        return store
    }()
    /// Currency's first-use question was answered with Tab this run (covers the moment before the saved setting).
    var currencyAllowedNow = false
    /// The user answered an online lookup's first-use question (currency, synonyms). Saves the setting.
    var onLookupConsent: ((OnlineLookup, Bool) -> Void)?
    let pickListPanel = PickListPanel()
    /// Autocorrect: a finder built with the current learned words (they change over time).
    let corrections: (() -> CorrectionFinder)?
    let learnedWords: (() -> Set<String>)?
    /// The spell check that knows the user's learned words (the Strong pass's guard), with or
    /// without screen context.
    var isMisspelled: (@Sendable (String) -> Bool)?
    /// Field whose prompt was last prewarmed (prefilled without decoding) on focus.
    var prewarmedField: FieldID?
    /// Shell-command mode in terminals: the user's shell history and what their shell knows.
    let shellHistory = ShellHistoryFile()
    /// Surface of the latest context: a shell prompt takes Right arrow instead of Tab.
    private var latestSurface: SurfaceKind = .unknown
    let shellEnvironment = ShellEnvironment()
    var emojiRepublisher: Task<Void, Never>?
    /// Escape on an emoji ghost: don't offer it again for the same text.
    var dismissedEmojiBefore: (field: FieldID, before: String)?
    /// Tab was pressed on a direct-prompt hint: open the answer panel.
    var onDirectPrompt: ((DirectPromptAsk) -> Void)?
    /// A panel's local model is writing (a Write for me draft, a direct prompt answer): typing in
    /// Hunch's own panel boxes gets no help until it is done, so no request interrupts it.
    var ownPanelBusy: () -> Bool = { false }
    /// A model command putting its result straight in: the read it started from, while it runs. Its
    /// field waits (no ghost, no request taking the model from it) until the result is in; any other
    /// read, Escape, typing or focus leaving cancels it (`cancelDirectCommand`).
    var directCommandStart: () -> TextContext? = { nil }
    var cancelDirectCommand: () -> Void = {}
    /// Dictation is listening or putting its words in (live words, then the cleaned text): the field's
    /// changes are Hunch's own typing, so nothing is corrected, suggested or shown until it is done.
    /// Reads still come in, for the insert to check the field against.
    var dictationHolds: () -> Bool = { false }
    private let ownPID = ProcessInfo.processInfo.processIdentifier
    /// Tells when a shown fix was skipped (typed past or Escape), so the word can be learned.
    var correctionSkips = CorrectionSkipTracker<FieldID>()
    /// Whether the field's text is arriving without key presses (dictation): no suggestions meanwhile.
    var keylessText = KeylessText()
    /// Autocorrect catch-up and automatic fixes (set by the app delegate).
    /// Suggested replies in empty fields (set by the app).
    var replies: SuggestedRepliesController?

    /// What became of a quick-replies bubble, for the live log (local only, with "Save typing samples").
    func noteRepliesOutcome(context: TextContext, replies: [String], result: String, tabs: Int, visible: Duration) {
        outcomes.noteReplies(context: context, replies: replies, result: result, tabs: tabs, visible: visible)
    }
    var autocorrect: AutocorrectFollowUp? {
        didSet {
            // After a fix behind the caret, the read it skipped is handled (a misspelled word right
            // after the fixed one is then checked too).
            autocorrect?.onFinished = { [weak self] expected in self?.replaySkippedRead(expectedBefore: expected) }
            autocorrect?.onPauseMissed = { [weak self] in
                guard let self, let context = self.latestContext?.context, !self.dictationHolds() else { return }
                self.scheduleRewrite(context, policy: self.policy(bundleID: context.app.bundleID, urlHost: context.urlHost))
            }
            autocorrect?.onEditStarted = { [weak self] in self?.send(.editBehindCaret) }
            autocorrect?.onFixMoment = { [weak self] delta, field in self?.noteFixMoment(delta, field: field) }
        }
    }
    /// The keyboard monitor's recent key presses with their timing (automatic fixes weighs
    /// swaps and doubles with them), and how to forget them (set by the app delegate).
    var keyTimingSnapshot: (() -> KeyTimingLog)?
    /// Words the user often mistypes (automatic fixes), set on each finder copy.
    var slipProfileSnapshot: (() -> SlipProfile?)?
    /// The learned words used in an app (its `AppKey`) or its category, offered as fixes first.
    var learnedHereSnapshot: ((String?) -> Set<String>?)?
    var resetKeyTiming: () -> Void = {}
    /// Dynamic Power Mode is on and currently in Efficiency (set by the app delegate). Autocorrect then
    /// acts like strength Light: spell checker only, no model.
    var isEfficiencyPower: () -> Bool = { false }

    /// Strong strength: the pause before the whole-field rewrite rereads the paragraph.
    var rewriteTimer: Task<Void, Never>?
    /// Clicks and arrow keys start no reread, only typing.
    var rereadGate = RereadGate()
    var rereadField: FieldID?
    /// A sentence end starts a pass after this short beat instead of the full pause.
    static let rewriteSentenceBeat: Duration = .milliseconds(150)

    /// What autocorrect does for this app now: its strength, capped to Light in Efficiency power mode.
    /// Every autocorrect use of the model goes through `usesModel` here.
    func correctionMode(_ policy: AppPolicy) -> CorrectionMode {
        CorrectionMode.resolve(chosen: policy.autocorrectStrength, efficiency: isEfficiencyPower())
    }
    /// Escape on a correction: don't offer a fix for that word again in this field.
    var dismissedCorrections: (field: FieldID, words: Set<String>)?
    /// Latest before-caret text per field, to re-check before a replacement deletes anything.
    var latestBefore: (field: FieldID, before: String)?
    /// The held-back placeholder on screen (Settings → General → Experimental): the field and text it
    /// was shown for. Any change there takes it away.
    var heldBackHint: (field: FieldID, before: String)?
    /// A fetch for the ghost built from this text came back with no alternatives: Option+Up/Down
    /// then pass through to the app instead of being swallowed.
    private var noAlternativesFor: (field: FieldID, before: String)?
    /// When the last Tab/Option+Tab accept happened: a word just accepted is not "corrected".
    var lastAcceptAt: ContinuousClock.Instant?
    /// The field and its before-caret text right after the last suggestion went in (`AcceptedText`).
    var lastAccepted: (field: FieldID, before: String)?
    /// Correction finder cached per learned-word set.
    var finderCache: (words: Set<String>, finder: CorrectionFinder)?
    /// Selection and marked text in the latest context per field: a mirror needs neither.
    private var latestEditState: (field: FieldID, hasSelection: Bool, hasMarkedText: Bool)?
    /// The last draw asked for a mirror (it covers the host's line until hidden).
    var mirrorShown = false

    var session = SuggestionSession()
    var inflight: Task<Void, Never>?
    /// The request `inflight` runs, once it has reached the model (past the typing pause).
    var inflightAtModel: RequestID?
    /// Superseded requests left running at the model: the session may still show their result
    /// when the text typed since is the start of it.
    var lateRequests: [UInt64: Task<Void, Never>] = [:]
    /// Streamed ghosts per request (perf.log only): when the model started on it, when the first
    /// words showed, and the last text shown before the final result.
    var streams: [UInt64: (start: ContinuousClock.Instant, first: Duration?, last: String?)] = [:]
    private var republisher: Task<Void, Never>?
    var holdReleaser: Task<Void, Never>?
    /// For the Tab-passed diagnostic: when the ghost was last drawn or hidden, and which event hid it.
    private var lastGhostShow: ContinuousClock.Instant?
    private var lastGhostHide: ContinuousClock.Instant?
    private var lastHideReason = "-"
    private var alternativesTask: Task<Void, Never>?
    /// The suggestion style picked with the style keys, for the rest of this field (nil = never
    /// pressed here; an id of nil = back on the app's own instructions, tag still shown).
    private var activeStyle: (field: FieldID, id: String?)?
    /// Styles picked per conversation (window titles on only), saved as hashed keys.
    private lazy var stickyStyles = StickyStyles.load(from: Self.stickyStylesURL)
    static let stickyStylesURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Hunch/sticky-styles.json")
    /// Shows the active style's name by the caret (nil hides it).
    private let styleTag: (StyleTagNames?, CGRect?) -> Void
    /// The field whose style tag a style key brought up. It stays up while the user steps through
    /// the styles (hiding the old suggestion doesn't take it down) and goes as soon as they type,
    /// accept, press Escape or leave the field.
    private var styleTagField: FieldID?

    /// Screen-measured baseline/x-height per line style (`TextCalibrator`).
    let calibrator: TextCalibrator

    /// Fields that report no text positions (Chrome's address bar, Google Docs, empty fields): where
    /// the caret was found on screen (`CaretLocator`).
    private let caretLocator: CaretLocator
    /// The field last read holding a spreadsheet formula, so the skip is logged once per formula.
    private var formulaField: FieldID?
    /// The last read had the host's own suggestion showing, so the skip is logged once per showing.
    private var hostSuggestionLogged = false
    /// The field whose ghost `draw` kept off screen for want of a caret: Tab and the other keys
    /// must not take a suggestion the user can't see.
    private var hiddenForNoCaret: FieldID?
    /// The latest context's geometry as the reader gave it, before `placedGeometry`.
    private var latestRawGeometry: (field: FieldID, geometry: CaretGeometry)?
    /// The same after `placedGeometry`: where the ghost goes (dynamic length's room is measured from it).
    var latestPlacedGeometry: (field: FieldID, geometry: CaretGeometry)?
    /// The focused field's last read, until focus leaves or is blocked (write for me starts from it).
    private(set) var latestContext: (context: TextContext, geometry: CaretGeometry)?
    /// The latest read, only while suggestions are on for its app: a field read just for autocorrect
    /// (suggestions off) is not material for Write for me.
    var latestSuggestionContext: (context: TextContext, geometry: CaretGeometry)? {
        guard let latest = latestContext, settings().enabled,
              policy(bundleID: latest.context.app.bundleID, urlHost: latest.context.urlHost).enabled else { return nil }
        // Docs: the caret found on screen (write-for-me opens there), not the hidden box at the page's top.
        if Self.isDocsBox(latest.geometry, context: latest.context), let placed = latestPlacedGeometry,
           placed.field == latest.context.field, !CaretPlacement.isNowhere(placed.geometry) {
            return (latest.context, placed.geometry)
        }
        return latest
    }
    /// The latest read for an insert waiting on the field (Write for me's draft, an Ask answer, a model
    /// command's result): also where only macros are on, since they work with
    /// the general Suggestions switch off.
    var latestInsertContext: TextContext? {
        guard let latest = latestContext?.context,
              InsertReadGate.allows(settings: settings(),
                                    policy: policy(bundleID: latest.app.bundleID, urlHost: latest.urlHost))
        else { return nil }
        return latest
    }
    /// Why focus was last blocked, while it still is (for dictation's privacy check).
    var latestBlock: (reason: BlockReason, app: AppIdentity?)?
    /// The Docs box last logged as skipped for having no screen context (one log line per field).
    private var docsNoScreenLogged: FieldID?

    /// Wait before asking the model: the typing pause from Settings (0...1000 ms; 0 = none). Counted from the
    /// field read, some 15 to 50 ms after the key: counting from the key made 21 % more requests in a replay
    /// for no clear gain (docs/features/overnight-improvements-20261222.md).
    var requestDelay: Duration {
        .milliseconds(min(max(settings().suggestionPauseMs, 0), 1000))
    }
    /// The last key press the accept shortcuts didn't take (perf.log: how long the field read took).
    private(set) var lastKeyDown: ContinuousClock.Instant?
    /// Well inside the arbiter's 1.5 s freshness window.
    static let republishInterval: Duration = .milliseconds(500)

    /// Lists the app (and site) of a field the user typed in (Settings → Apps).
    private let notePlaceUsed: (TextContext) -> Void
    /// Why focus is blocked, for the menu's problem line (names the Secure Input owner).
    private let onBlocked: (BlockReason, AppIdentity?) -> Void

    init(engine: @escaping (AppPolicy) -> (any CompletionEngine)?, keyboard: any KeyboardMonitoring,
         arbiter: any AcceptanceArbitrating, presenter: any GhostPresenting, modeChooser: any GhostModeChoosing,
         inserter: any TextInserting, policies: any AppPolicyResolving, settings: @escaping () -> HunchSettings,
         noteTyping: @escaping () -> Void, setEditableFocus: @escaping (Bool) -> Void = { _ in },
         screen: ScreenContextController? = nil, requestFreshContext: @escaping () -> Void = {},
         requestForcedContext: (() -> Void)? = nil,
         learning: LearningController? = nil, clipboard: ClipboardContextController? = nil,
         corrections: (() -> CorrectionFinder)? = nil, learnedWords: (() -> Set<String>)? = nil,
         inputMethodKind: @escaping () -> InputMethodKind = { .plainLayout },
         notePlaceUsed: @escaping (TextContext) -> Void = { _ in },
         calibrationStore: CalibrationStore = CalibrationStore(fileURL: nil),
         anchorStore: TypedAnchorStore = TypedAnchorStore(fileURL: nil),
         onBlocked: @escaping (BlockReason, AppIdentity?) -> Void = { _, _ in },
         styleTag: @escaping (StyleTagNames?, CGRect?) -> Void = { _, _ in }) {
        self.styleTag = styleTag
        self.onBlocked = onBlocked
        self.calibrator = TextCalibrator(store: calibrationStore)
        self.caretLocator = CaretLocator(anchorStore: anchorStore)
        self.notePlaceUsed = notePlaceUsed
        self.inputMethodKind = inputMethodKind
        self.learnedWords = learnedWords
        self.corrections = corrections
        self.clipboard = clipboard
        self.requestFreshContext = requestFreshContext
        self.requestForcedContext = requestForcedContext ?? requestFreshContext
        self.learning = learning
        self.engine = engine
        self.keyboard = keyboard
        self.arbiter = arbiter
        self.presenter = presenter
        self.modeChooser = modeChooser
        self.inserter = inserter
        self.policies = policies
        self.settings = settings
        self.hints = FloatingHints(settings: settings)
        self.noteTyping = noteTyping
        self.setEditableFocus = setEditableFocus
        self.screen = screen
        clipboard?.focus = { [weak self] frontmost in self?.clipboardFocus(frontmost: frontmost) }
        caretLocator.hooks = CaretLocator.Hooks(
            latestContext: { [weak self] in self?.latestContext },
            latestBefore: { [weak self] in self?.latestBefore },
            policy: { [weak self] bundleID, urlHost in
                self?.policy(bundleID: bundleID, urlHost: urlHost) ?? .default
            },
            screenOn: { [weak self] policy in self?.screenOn(policy) ?? false },
            screenCard: { [weak self] context, geometry, policy, estimated in
                self?.screenCard.trigger(context, geometry: geometry, policy: policy, estimatedCaret: estimated,
                                         suggestionsOn: true)
            },
            redraw: { [weak self] field in self?.redrawPlaced(field: field) })
        hints.hooks = FloatingHints.Hooks(
            latestContext: { [weak self] in self?.latestContext },
            otherCardShowing: { [weak self] in self.map { $0.newAppChip.isShowing || $0.screenCard.isShowing } ?? false },
            hideOtherCards: { [weak self] in
                self?.newAppChip.hide()
                self?.screenCard.hide()
            })
        calibrator.hooks = TextCalibrator.Hooks(
            latestBefore: { [weak self] in self?.latestBefore },
            measured: { [weak self] key in
                guard let self, let visible = self.session.visibleGhost,
                      TextCalibrator.key(for: visible) == key else { return }
                self.draw(visible, policy: self.policy(bundleID: visible.app.bundleID, urlHost: visible.urlHost))
            })
    }

    // MARK: Inputs

    func handle(_ event: FocusEvent) {
        switch event {
        case .context(let context, let rawGeometry):
            // An app Hunch hasn't listed yet that starts off: the first typing lists it, nothing else. Its
            // text isn't kept (only whether the field is empty is used).
            let policy = policy(bundleID: context.app.bundleID, urlHost: context.urlHost)
            if policy.listsOnTyping {
                setEditableFocus(false)
                latestContext = nil
                latestRawGeometry = nil
                latestPlacedGeometry = nil
                latestBefore = nil
                latestBlock = nil
                if !context.before.isEmpty { notePlaceUsed(context) }
                send(.blocked)
                return
            }
            let inOwnPanel = context.app.pid == ownPID
            // A model command putting its result straight in: while its field is as it was, keep the
            // newest read (the insert checks the field against it) but show and ask for nothing. Any
            // other read (another field or app, the caret moved, typing) means the user moved on: the
            // command is cancelled and this read is handled as usual.
            if let started = directCommandStart() {
                if DirectCommandWatch.stillWaiting(started: started, read: context) {
                    latestContext = (context, rawGeometry)
                    send(.blocked)
                    return
                }
                Self.perf("direct command cancelled: field changed or focus moved")
                cancelDirectCommand()
            }
            if !inOwnPanel, dictationHolds() {
                keylessText.noteOwnInsert()
                setEditableFocus(true)
                // Dictating into another field: the last field's undo and marks end, as when focus leaves.
                if let previous = latestBefore?.field, previous != context.field { autocorrect?.focusEnded() }
                latestRawGeometry = (context.field, rawGeometry)
                latestContext = (context, rawGeometry)
                latestBlock = nil
                rewriteTimer?.cancel()
                send(.blocked)
                return
            }
            if inOwnPanel, ownPanelBusy() {
                latestContext = nil
                latestBefore = nil
                send(.blocked)
                return
            }
            setEditableFocus(true)
            // Key presses typed in another field are not this field's words.
            if let previous = latestBefore?.field, previous != context.field { resetKeyTiming() }
            // A suggestion style lasts for the rest of its field.
            if let style = activeStyle, style.field != context.field {
                activeStyle = nil
                dismissStyleTag()
            }
            latestRawGeometry = (context.field, rawGeometry)
            latestContext = (context, rawGeometry)
            latestBlock = nil
            let geometry = placedGeometry(rawGeometry, context: context)
            latestPlacedGeometry = (context.field, geometry)
            caretLocator.watchDocsScroll(Self.isDocsBox(rawGeometry, context: context))
            // A macro before the caret (a trigger and a query with a result, Ask included): only its
            // ghost shows. The query is not typing to learn from, correct or complete.
            if !inOwnPanel, showMacroIfTriggered(context, geometry: geometry, policy: policy) {
                latestBefore = (context.field, context.before)
                latestSurface = context.metadata.surface
                latestEditState = (context.field, context.selectionLength > 0, context.hasMarkedText)
                return
            }
            // Autocorrect works with suggestions off (globally or for this app); everything else that
            // reads the field (screen context, learning, suggestion requests) waits for suggestions.
            // Docs' hidden box: its caret is found by capturing the window, so no screen context
            // (global or the site's) means no suggestions there (job 121).
            let docsAllowed = DocsCanvas.suggestionsAllowed(
                isDocsBox: Self.isDocsBox(rawGeometry, context: context),
                screenContext: screenOn(policy))
            if !docsAllowed, docsNoScreenLogged != context.field {
                Self.perf("skip: docs needs screen context app=\(context.urlHost ?? context.app.bundleID)")
            }
            docsNoScreenLogged = docsAllowed ? nil : context.field
            let suggestionsOn = settings().enabled && policy.enabled && docsAllowed
            if suggestionsOn { caretLocator.learnEmptyFieldStart(context, geometry: rawGeometry) }
            // Only where suggestions are on: Safari (Private by default) gets no Docs hint.
            hints.showDocsBrailleIfNeeded(context, geometry: rawGeometry, suggestionsOn: suggestionsOn)
            // Typing in an app or site lists it in Settings → Apps.
            if !context.before.isEmpty { notePlaceUsed(context) }
            newAppChip.noteContext(context, geometry: rawGeometry)
            screenCard.noteContext(context, geometry: rawGeometry)
            if suggestionsOn { screen?.noteContext(context, geometry: geometry, policy: policy) }
            autocorrect?.preContext(context)
            if suggestionsOn {
                // The tone the newest request read here: typing in a formal conversation doesn't count
                // toward shorthand habits.
                let known = shorthandTone?.field == context.field ? shorthandTone : nil
                // While autocorrect is changing the text, the reads show Hunch's own retyping: no emoji
                // counted from them (review 5 U6).
                learning?.noteContext(context, countsShorthand: ShorthandGate.countsTyping(
                    threadTone: known?.tone, pickedStyleID: known?.styleID),
                    ownEdit: autocorrect?.busy ?? false)
                evalCapture.noteContext(context)
                outcomes.noteContext(context)
            } else {
                outcomes.focusEnded()
                // Suggestions are off here, so learning doesn't hear this field: let it forget the last one,
                // or autocorrect's skips and rejections here would count under that field's allowance.
                learning?.noteFocusEnded()
            }
            latestBefore = (context.field, context.before)
            latestSurface = context.metadata.surface
            latestEditState = (context.field, context.selectionLength > 0, context.hasMarkedText)
            composition.setInputMethod(inputMethodKind())
            composition.context(field: context.field, before: context.before)
            republishIfTabBlockChanged()
            replies?.noteContext(context, geometry: effectGeometry(rawGeometry, context: context), policy: policy,
                                 suggestionsOn: suggestionsOn)
            // While an autocorrect fix moves the caret around, its reads are not typing; while the model
            // chooses for ambiguous words, reads wait (no suggestion request may supersede the
            // scoring) and the newest is handled once it is done.
            if compositionBusy || autocorrect?.busy == true || autocorrect?.isChoosing == true { return }
            scheduleRewrite(context, policy: policy)
            // Chat boxes stay the same field across messages: an emptied box (message sent)
            // forgets corrections the user dismissed with Escape.
            if context.before.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               dismissedCorrections?.field == context.field {
                dismissedCorrections = nil
            }
            let skipped = correctionSkips.update(field: context.field, before: context.before)
            if let autocorrect {
                autocorrect.noteContext(context, skipped: skipped)
            } else if let skipped {
                learning?.noteCorrectionSkipped(skipped)
            }
            // A shell command gets neither emoji (`scp host:path`) nor spelling fixes, and its
            // suggestion starts with the first typed character.
            let shell = context.metadata.surface == .shell
            // Autocorrect alone (suggestions off) still needs the model for its choices: load it on a
            // new field the same way, with the field's own text only.
            if !suggestionsOn, !shell, correctionMode(policy).usesModel, autocorrect?.looksBehindCaret(policy) == true {
                prewarmIfNewField(context, policy: policy, autocorrectOnly: true)
            }
            // A spreadsheet formula: no emoji, no fixes, and the session asks for nothing.
            let formula = SpreadsheetFormula.isFormula(in: context)
            if formula, formulaField != context.field {
                Self.perf("skip: spreadsheet formula app=\(context.urlHost ?? context.app.bundleID)")
            }
            formulaField = formula ? context.field : nil
            if !shell, !formula, showEmojiIfTriggered(context, geometry: geometry, policy: policy) { return }
            if !shell, !formula, showCorrectionIfMisspelled(context, geometry: geometry, policy: policy) { return }
            guard suggestionsOn else {
                send(.blocked)
                return
            }
            if autocorrect?.isOfferingFix == true {
                send(.blocked)
                return
            }
            if context.hostSuggestionShowing, !hostSuggestionLogged {
                Self.perf("skip: host suggestion showing app=\(context.urlHost ?? context.app.bundleID)")
            }
            hostSuggestionLogged = context.hostSuggestionShowing
            prewarmIfNewField(context, policy: policy)
            caretLocator.locateTypedTextIfNeeded(context, geometry: rawGeometry, policy: policy)
            if keylessText.isArriving(field: context.field, before: context.before, after: context.after) {
                send(.blocked)
                return
            }
            // Code editors and terminals suggest code; elsewhere a link, path or identifier gets no prose.
            let codeSurface = shell || [.code, .terminal].contains(context.metadata.surface)
            send(.context(context, geometry, midLineEnabled: policy.midLineEnabled,
                          minWords: shell ? 0 : HunchSettings.requiredWords(
                              start: policy.minWordsBeforeSuggesting ?? settings().minWordsBeforeSuggesting),
                          atToken: !codeSurface && NeverTouch.suggestionsWait(before: context.before)))
        case .blocked(let reason, let app):
            if directCommandStart() != nil { cancelDirectCommand() }
            newAppChip.noteBlocked(app: app)
            screenCard.noteBlocked(app: app)
            latestContext = nil
            latestBlock = (reason, app)
            onBlocked(reason, app)
            focusEnded()
            send(.blocked)
        case .focusLost:
            if directCommandStart() != nil { cancelDirectCommand() }
            latestContext = nil
            latestBlock = nil
            focusEnded()
            send(.focusLost)
        }
    }

    /// Focus left the field (blocked or lost): everything that follows a field lets it go.
    private func focusEnded() {
        replies?.focusEnded()
        composition.focusLost()
        republishIfTabBlockChanged()
        correctionSkips.reset()
        rewriteTimer?.cancel()
        autocorrect?.focusEnded()
        clearEmoji()
        setEditableFocus(false)
        screen?.focusEnded()
        evalCapture.focusEnded()
        outcomes.focusEnded()
        learning?.noteFocusEnded()
        resetKeyTiming()
        dismissStyleTag()
        hideFloatingCards()
    }

    func handle(_ event: TypingEvent) {
        switch event {
        case .keyDown(let chord, let isCharacter):
            Self.perf("key character=\(isCharacter)")
            // Escape or typing while a model command works cancels it (its result would replace text
            // the user is changing).
            if directCommandStart() != nil, isCharacter || chord == .escape {
                Self.perf("direct command cancelled: \(isCharacter ? "typing" : "escape")")
                cancelDirectCommand()
            }
            composition.setInputMethod(inputMethodKind())
            composition.keyDown(chord, isCharacter: isCharacter)
            republishIfTabBlockChanged()
            // Any key the accept tap didn't swallow invalidates an emoji ghost (the trigger text may
            // have changed); the next context shows it again if the trigger is still there.
            clearEmoji()
            replies?.noteKeyDown(chord)
            // Typing (or any key but the style keys themselves) puts the style tag away.
            let bindings = settings().bindings
            if !ChordMatcher.matches(chord, bindings.styleNext), !ChordMatcher.matches(chord, bindings.stylePrevious) {
                dismissStyleTag()
            }
            noteTyping()
            lastKeyDown = .now
            keylessText.noteKey()
            screen?.noteTyping()
            learning?.noteTyping()
            outcomes.keyDown(isCharacter: isCharacter)
            autocorrect?.noteKeyDown(plainBackspace: ChordMatcher.isPlainBackspace(chord), isCharacter: isCharacter)
            if ChordMatcher.isPlainTab(chord) { logTabPassed() }
            if isCharacter, session.isHoldingForEdit(now: .now) {
                // Typed on while autocorrect edits: Tab no longer belongs to the hidden suggestion.
                send(.characterTyped)
                if session.visibleGhost == nil, emojiGhost == nil {
                    holdReleaser?.cancel()
                    holdReleaser = nil
                    arbiter.publish(nil)
                    keyboard.setAcceptTapEnabled(false)
                }
            }
        case .mouseDown:
            composition.mouseDown()
            replies?.noteMouseDown()
            republishIfTabBlockChanged()
            // Clicks alone don't hide the ghost (that broke screenshots, whose region drag is a
            // click). A click that moves the caret, selects, or changes focus already clears it
            // through the next context; ask for that context right away.
            requestFreshContext()
        case .secureInputChanged(let on):
            if on {
                replies?.focusEnded()
                correctionSkips.reset()
                autocorrect?.focusEnded()
                clearEmoji()
                learning?.secureInputStarted()
                outcomes.focusEnded()
            }
            send(.secureInputChanged(on))
        case .accept(let action):
            acceptHoldsKeys = true
            defer { releaseAcceptKeysIfDone() }
            keylessText.noteKey()
            tearDownMirror()
            dismissStyleTag()
            if let emoji = emojiGhost {
                acceptEmoji(emoji)
                return
            }
            composition.setInputMethod(inputMethodKind())
            if compositionBusy {
                if queuedAccepts.count < SuggestionSession.maxPendingAccepts { queuedAccepts.append(action) }
                return
            }
            if composition.needsFinishBeforeAccept, let ghost = session.visibleGhost {
                let text = composition.composedText
                if composition.hasPhoneticSymbols { return }   // belongs to the input method
                if !text.isEmpty {
                    acceptThroughComposition(action, ghost: ghost, startBefore: composition.startBefore,
                                             composed: text, field: composition.field)
                    return
                }
            }
            send(.accept(action, settings().wordUnits))
        }
    }

    /// Lets the keys typed since the accept go to the app, once everything it inserts is posted.
    private func releaseAcceptKeysIfDone() {
        guard acceptHoldsKeys, !compositionBusy, !session.hasPendingInsert, replacementInserts == 0 else { return }
        acceptHoldsKeys = false
        keyboard.releaseAcceptHold()
    }

    /// Runs the insert of an accepted emoji, fix or macro; keys typed meanwhile wait for it.
    func insertReplacement(_ insert: @escaping @MainActor () async -> Void) {
        replacementInserts += 1
        Task {
            await insert()
            replacementInserts -= 1
            releaseAcceptKeysIfDone()
        }
    }

    // MARK: Composition

    private var tabBlockedByComposition: Bool { composition.composing && composition.hasPhoneticSymbols }

    var tabAllowed: Bool { !tabBlockedByComposition }

    /// Republishes the arbiter snapshot when Tab starts or stops belonging to the input method.
    private func republishIfTabBlockChanged() {
        let blocked = tabBlockedByComposition
        guard blocked != publishedTabBlock else { return }
        publishedTabBlock = blocked
        if let ghost = session.visibleGhost {
            publish(ghost, policy: policy(bundleID: ghost.app.bundleID, urlHost: ghost.urlHost))
        } else if let emoji = emojiGhost {
            publishEmoji(policy: policy(bundleID: emoji.app.bundleID, urlHost: emoji.urlHost))
        }
    }

    /// Tab on a ghost while the typed characters are an uncommitted composition: the input method
    /// would swallow our inserted text. Cancel the composition with Escape, wait for the field to
    /// drop it, type the characters back as ordinary text, then accept as usual.
    private func acceptThroughComposition(_ action: AcceptAction, ghost: GhostState, startBefore: String,
                                          composed: String, field: FieldID?) {
        compositionBusy = true
        queuedAccepts = []
        let policy = policy(bundleID: ghost.app.bundleID, urlHost: ghost.urlHost)
        let inserter = self.inserter
        Task { [weak self] in
            var reverted = false
            let fired = Self.commitCompositionBySwitchingInputSource
                ? await InputMethodState.shared.commitCompositionBySwitching()
                : inserter.pressKey(53, into: ghost.app)
            if fired {
                let deadline = ContinuousClock.now + Self.compositionCancelTimeout
                while ContinuousClock.now < deadline {
                    self?.requestFreshContext()
                    try? await Task.sleep(for: .milliseconds(25))
                    guard let self else { return }
                    if self.latestBefore?.field == field, self.latestBefore?.before == startBefore {
                        reverted = true
                        break
                    }
                }
            }
            var proceed = true
            DrawDebugLog.note("ime tab: escape reverted=\(reverted) composedLen=\(composed.count)")
            if reverted {
                let outcome = await inserter.insert(composed, into: ghost.app, mode: policy.insertion,
                                                    chunkSize: policy.injectionChunkSize ?? 16,
                                                    workarounds: policy.insertionWorkarounds)
                DrawDebugLog.note("ime tab: retype outcome=\(outcome)")
                if case .failed = outcome { proceed = false }
            }
            guard let self else { return }
            self.composition.end()
            self.compositionBusy = false
            self.republishIfTabBlockChanged()
            let options = self.settings().wordUnits
            let queued = self.queuedAccepts
            self.queuedAccepts = []
            DrawDebugLog.note("ime tab: proceed=\(proceed) ghostVisible=\(self.session.visibleGhost != nil) remainingLen=\(self.session.visibleGhost?.remaining.count ?? -1)")
            if proceed { self.send(.accept(action, options)) }
            for next in queued { self.send(.accept(next, options)) }
            self.releaseAcceptKeysIfDone()
        }
    }

    /// After an accept insert: the field should show the inserted text before the caret. When it
    /// still shows exactly what it showed before the insert, the host dropped the text; give the
    /// ghost back. Anything unclear (the user typed on, a different field, no fresh read, a host not
    /// known to report inserts in time: `InsertReadBack`) restores nothing, or a second Tab would type
    /// the words twice.
    private func verifyInsert(_ text: String, app: AppIdentity, urlHost: String?, field: FieldID?, preBefore: String?) {
        insertVerifier?.cancel()
        guard let field, let preBefore else { return }
        insertVerifier = Task { [weak self] in
            let deadline = ContinuousClock.now + Self.insertVerifyTimeout
            while ContinuousClock.now < deadline {
                self?.requestFreshContext()
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, let self else { return }
                guard let latest = self.latestBefore, latest.field == field else { return }
                if InsertReadBack.shows(text, before: latest.before, preBefore: preBefore) {
                    self.insertReadBack.noteShown(app: app, urlHost: urlHost)
                    return
                }
            }
            guard !Task.isCancelled, self?.latestBefore?.before == preBefore else { return }
            // Unchanged reads aren't delivered, so the text above may be an old one: ask for one that is.
            let asked = ContinuousClock.now
            self?.requestForcedContext()
            var fresh: String?
            while ContinuousClock.now - asked < Self.insertLostReadTimeout, fresh == nil {
                try? await Task.sleep(for: .milliseconds(30))
                guard !Task.isCancelled, let self else { return }
                if let latest = self.latestContext?.context, latest.field == field, latest.capturedAt >= asked {
                    fresh = latest.before
                }
            }
            guard !Task.isCancelled, let self else { return }
            guard self.insertReadBack.isLost(app: app, urlHost: urlHost, preBefore: preBefore, fresh: fresh) else {
                DrawDebugLog.note("insert not seen len=\(text.count) freshRead=\(fresh != nil): not given back")
                return
            }
            DrawDebugLog.note("insert lost len=\(text.count): field unchanged after verify window")
            self.send(.insertLost(text))
        }
    }

    /// For a paste about to be made: whether the field shows `text` yet, so the user's clipboard can come
    /// back (`UnicodeEventInserter.landingCheck`). True when there is no field to read it from.
    func pasteLanding(_ text: String) -> @MainActor () -> Bool {
        guard let start = latestContext?.context else { return { true } }
        return { [weak self] in
            guard let self, let now = self.latestContext?.context, now.field == start.field else { return true }
            if InsertReadBack.shows(text, before: now.before, preBefore: start.before) { return true }
            self.requestFreshContext()
            return false
        }
    }

    /// Who the writer is: "Name: …" from the macOS account's full name (skipped when it is empty or
    /// just the short login name), then the "About me" text. Nil when both are empty.
    static func aboutWriter(aboutMe: String) -> String? {
        SuggestionRequestBuilder.aboutWriter(aboutMe: aboutMe, fullName: NSFullUserName(), loginName: NSUserName())
    }

    /// A conversation's tone (`ThreadTone`) kept per conversation (`ConversationKey`), read again when the
    /// number of messages on screen changes (`ThreadToneCache`).
    private var threadTones = ThreadToneCache()

    /// Fields read as part of an official form (`OfficialForm`), kept while the app runs.
    private var officialForms = OfficialForm.Memory()

    /// Whether `context`'s field belongs to an official form. The window title is only read here, on the Mac; it goes
    /// into a prompt only where window titles are allowed as context.
    func officialForm(for context: TextContext, screen excerpt: String?) -> OfficialForm.Reading {
        officialForms.reading(key: "\(context.field.pid):\(context.field.elementHash):\(context.urlHost ?? "")",
                              screen: excerpt, label: context.metadata.label ?? context.metadata.placeholder,
                              title: context.windowTitle, host: context.urlHost, surface: context.metadata.surface)
    }

    /// The tone and picked style the newest suggestion request saw, for the field it was for: they turn
    /// "Allow chat shorthand" off in a formal conversation (`ShorthandGate`). Nil until a request runs.
    var shorthandTone: (field: FieldID, tone: ThreadTone?, styleID: String?)?

    /// Whether this request's suggestion may use the user's own chat shorthand: "Use my chat shorthand" on,
    /// learning allowed here, a chat screen and the conversation clearly casual.
    /// Reads the tone `makeRequest` just stored for the field.
    func shorthandSwaps(policy: AppPolicy, context: TextContext) -> Bool {
        guard settings().learning.enabled,
              CodeSurfaceRules.learningAllowed(policy: policy, surface: context.metadata.surface) else { return false }
        let known = shorthandTone?.field == context.field ? shorthandTone : nil
        return ShorthandGate.suggestionsSwap(settingOn: settings().suggestionsUseChatShorthand,
                                             isChat: context.metadata.surface == .chat,
                                             threadTone: known?.tone, pickedStyleID: known?.styleID)
    }

    /// Whether autocorrect leaves chat shorthand alone in `field`: the setting (global and per app), turned
    /// off where the newest request read the conversation as formal or saw the Formal style picked.
    func shorthandOutcome(policy: AppPolicy, field: FieldID) -> ShorthandGate.Outcome {
        let known = shorthandTone?.field == field ? shorthandTone : nil
        return ShorthandGate.decide(settingAllows: settings().autocorrectLeaveChatShorthand && policy.leavesChatShorthand,
                                    threadTone: known?.tone, pickedStyleID: known?.styleID)
    }

    /// The tone of the conversation around `context`, with the field's own text as the user's draft (nil when
    /// neither the screen nor the draft gives a clear tone),
    /// how it was reached, and the conversation it is kept under (nil: this field only).
    func threadToneReading(for context: TextContext, screen excerpt: String?)
        -> (reading: ThreadToneReading, conversation: String?) {
        let conversation = ConversationKey.make(bundleID: context.app.bundleID, urlHost: context.urlHost,
                                                windowTitle: context.windowTitle, appName: context.app.localizedName)
        let key = conversation ?? "field:\(context.field.pid):\(context.field.elementHash)"
        // What the user is typing counts too, as one more of their messages (an empty chat has only that).
        let reading = threadTones.reading(key: key, screen: excerpt, surface: context.metadata.surface,
                                          writerName: NSFullUserName(), draft: context.before + context.after)
        return (reading, conversation)
    }

    /// The console's tone line for a request (crunch job 107); nil while the console is closed.
    func toneDiagnostic(_ tone: (reading: ThreadToneReading, conversation: String?), context: TextContext,
                        policy: AppPolicy, style: String?) -> String? {
        guard DiagnosticRecorder.shared.isEnabled else { return nil }
        let resolved = policies.resolve(bundleID: context.app.bundleID, urlHost: context.urlHost)
        let category = resolved.sources.lazy.compactMap { key -> String? in
            if case .category(let name) = key { return name } else { return nil }
        }.first
        let line = tone.reading.consoleLine(style: style, placeTone: policy.tone, category: category)
        let kept: String
        if let conversation = tone.conversation {
            // The key carries the window title: shown only where titles are allowed as context.
            kept = settings().windowTitleContextEnabled ? "Kept for the conversation \"\(conversation)\""
                : "Kept for this conversation (named by its window title, hidden while window titles are off as context)"
        } else {
            kept = "Kept for this text field only (no conversation name in the window title)"
        }
        return line + "\n" + kept
    }

    /// A completion suggestion (not an emoji or spelling fix) is showing.
    var showsSuggestion: Bool { emojiGhost == nil && session.visibleGhost != nil }

    /// Escape with a visible ghost: clear it and, depending on settings, pause briefly.
    func dismissFromEscape() {
        tearDownMirror()
        dismissStyleTag()
        if let emoji = emojiGhost {
            // Esc on GIF search's first-use question: not now (the kind turns off; Settings turns it back on).
            if emoji.isGIF, gifSearch.phase == .consent { onGIFConsent?(false) }
            if emoji.isWords, wordLookup.phase == .consent { onLookupConsent?(.synonyms, false) }
            if let lookup = emoji.lookupConsent { onLookupConsent?(lookup, false) }
            dismissedEmojiBefore = (emoji.field, emoji.before)
            if emoji.struckText != nil {
                if let word = correctionSkips.escaped() { learning?.noteCorrectionSkipped(word) }
                autocorrect?.noteEscaped()
                // Remember the misspelled word itself (struck text minus trailing space/punctuation).
                let word = (emoji.struckText ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).lowercased()
                var words = dismissedCorrections?.field == emoji.field ? (dismissedCorrections?.words ?? []) : []
                words.insert(word)
                dismissedCorrections = (emoji.field, words)
            }
            clearEmoji()
            return
        }
        if session.visibleGhost != nil {
            learning?.noteDismissed()
            outcomes.noteDismissed()
        }
        send(.escape(pauseBriefly: settings().escapeBehavior == .dismissAndPauseBriefly))
    }

    /// The catch-up shortcut was consumed: fix the newest missed word in place.
    func catchUpMissedFix() {
        let context = latestContext?.context
        autocorrect?.catchUp(field: context?.field, app: context?.app,
                             policy: context.map { policy(bundleID: $0.app.bundleID, urlHost: $0.urlHost) })
    }

    /// The revert shortcut was consumed: put back what was typed for the newest fix in the field.
    func revertNewestFix() {
        let context = latestContext?.context
        autocorrect?.revertNewest(field: context?.field, app: context?.app,
                                  policy: context.map { policy(bundleID: $0.app.bundleID, urlHost: $0.urlHost) })
    }

    /// A word was picked in the bubble over an underlined word (the typed word reverts a fix; nil leaves an
    /// unfixed one as typed).
    func changeMarkedFix(id: Int, to word: String?) {
        let context = latestContext?.context
        autocorrect?.changeMarked(id: id, to: word, field: context?.field, app: context?.app,
                                  policy: context.map { policy(bundleID: $0.app.bundleID, urlHost: $0.urlHost) })
    }

    /// The bubble over an underlined word opened: a suggestion showing or on its way makes room.
    func fixBubbleOpened() { send(.blocked) }

    /// The text under the lines scrolled: they are placed again.
    func fixMarksScrolled() {
        guard let field = latestContext?.context.field else { return }
        autocorrect?.marks.placeAgain(field: field)
    }

    /// What the bubble over an underlined word offers: an unfixed one's guesses, or for a fixed one the
    /// other words the finder sees for the typed word in this field's context.
    func fixChoices(id: Int) -> FixChoices? {
        guard let autocorrect, let context = latestContext?.context else { return nil }
        let policy = policy(bundleID: context.app.bundleID, urlHost: context.urlHost)
        let finder = corrections.map { cachedFinder($0, policy: policy, field: context.field,
                                                    bundleID: context.app.bundleID, urlHost: context.urlHost,
                                                    windowTitle: titleForWords(context)) }
        return autocorrect.choices(id: id) { typed, head, current in
            finder?.alternatives(for: typed, head: head, current: current) ?? []
        }
    }

    /// Command+Z while Hunch's newest fix can be put back was consumed: put it back.
    func undoFixStep() {
        let context = latestContext?.context
        autocorrect?.undoFixStep(field: context?.field, app: context?.app,
                                 policy: context.map { policy(bundleID: $0.app.bundleID, urlHost: $0.urlHost) })
    }

    /// Backspace straight after an automatic fix was consumed: restore the original word.
    func undoAutoFix() {
        let context = latestContext?.context
        autocorrect?.undoAutoFix(field: context?.field, app: context?.app,
                                 policy: context.map { policy(bundleID: $0.app.bundleID, urlHost: $0.urlHost) })
    }

    /// Option+Down / Option+Up on a visible suggestion.
    func cycleAlternative(forward: Bool) {
        // Up/Down on the pick list: move the highlight, and the ghost with it.
        if var pick = pickList, let shown = emojiGhost {
            pick.selected = PickListRules.move(pick.selected, count: pick.ghosts.count, forward: forward)
            var ghost = pick.ghosts[pick.selected]
            ghost.geometry = shown.geometry
            pick.ghosts[pick.selected] = ghost
            drawReplacement(ghost, caretAtLineEnd: pick.caretAtLineEnd,
                            policy: policy(bundleID: ghost.app.bundleID, urlHost: ghost.urlHost), pick: pick)
            return
        }
        guard emojiGhost == nil else { return }
        send(.cycleAlternative(forward: forward))
    }

    /// The style keys on a visible suggestion: step around the ring (forward = next style, back = the
    /// one before; the app's own instructions sit between the last and the first) and ask again.
    func switchStyle(forward: Bool) {
        guard emojiGhost == nil, let ghost = session.visibleGhost else { return }
        let styles = settings().suggestionStyles
        guard !SuggestionStyleRing.usable(styles).isEmpty else { return }
        let current = latestContext.flatMap { $0.0.field == ghost.field ? style(for: $0.0) : nil }
        let next = SuggestionStyleRing.step(from: current?.id, forward: forward, styles: styles)
        activeStyle = (ghost.field, next)
        // With window titles on, the pick sticks to this conversation (back to the automatic tone forgets it).
        if let context = latestContext?.0, context.field == ghost.field, let key = stickyKey(for: context) {
            stickyStyles.set(next, for: key)
            stickyStyles.save(to: Self.stickyStylesURL)
        }
        styleTagField = ghost.field
        noAlternativesFor = nil
        send(.forceActivate)
        // The tag shows at once, before the new suggestion arrives (dropping the old one hid it),
        // and slides the way the ring moved.
        var names = styleTagNames(for: ghost)
        names?.step = forward ? .forward : .back
        styleTag(names, ghost.geometry.caretRect)
    }

    /// Takes the style tag down until the next style key press.
    func dismissStyleTag() {
        styleTagField = nil
        styleTag(nil, nil)
    }

    /// The style tag for `ghost`'s field while a style key brought it up; nil otherwise. The
    /// app's own chip is named after where its instructions come from (the app, site or category).
    private func styleTagNames(for ghost: GhostState) -> StyleTagNames? {
        guard styleTagField == ghost.field, let active = activeStyle, active.field == ghost.field else { return nil }
        // Between the last style and the first: the automatic tone (the conversation's, else the place's).
        return SuggestionStyleRing.tag(for: active.id, styles: settings().suggestionStyles, ownName: "Auto")
    }

    /// The style in use for the field, if one is on and still enabled: picked in this field, else (window
    /// titles on) the one picked earlier in this conversation.
    func style(for context: TextContext) -> SuggestionStyle? {
        let id: String?
        if let active = activeStyle, active.field == context.field { id = active.id }
        else if let key = stickyKey(for: context) { id = stickyStyles.style(for: key) }
        else { id = nil }
        return SuggestionStyleRing.style(id, in: settings().suggestionStyles)
    }

    /// The conversation a picked style sticks to: only while window titles are allowed as context.
    private func stickyKey(for context: TextContext) -> String? {
        guard settings().windowTitleContextEnabled else { return nil }
        return ConversationKey.make(bundleID: context.app.bundleID, urlHost: context.urlHost,
                                    windowTitle: context.windowTitle, appName: context.app.localizedName)
    }

    /// Alternatives for the visible suggestion: the same request with first-token fan-out 3 (the
    /// engine returns the other branches' suggestions). Independent of the main request lineage.
    private func fetchAlternatives(id: RequestID, context: TextContext) {
        alternativesTask?.cancel()
        let policy = policy(bundleID: context.app.bundleID, urlHost: context.urlHost)
        guard settings().enabled, let engine = engine(policy) else { return }
        var request = makeRequest(id: id, context: context, policy: policy)
        request.decode.firstTokenFanout = max(3, request.decode.firstTokenFanout)
        let learning = self.learning
        alternativesTask = Task { [weak self] in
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
            guard let result = try? await engine.complete(request, partial: { _ in }), !Task.isCancelled,
                  let self else { return }
            DiagnosticNotes.judge(id, .notApplicable, note: "Alternatives for the suggestion on screen (Option+Up/Down).")
            let shown = self.session.visibleGhost?.remaining
            let useful = result.alternatives.contains { alt in
                alt.contains(where: { !$0.isWhitespace }) && alt != shown
            }
            if !useful {
                self.noAlternativesFor = (context.field, context.before)
                if let ghost = self.session.visibleGhost {
                    self.publish(ghost, policy: self.policy(bundleID: ghost.app.bundleID, urlHost: ghost.urlHost))
                }
            }
            self.send(.alternatives(id: id, list: result.alternatives, requestContext: context))
        }
    }

    /// Someone else's new message arrived on screen (screen context read through Accessibility): a
    /// new suggestion, unless autocorrect, composition, a command or an emoji suggestion is under way
    /// (the same holds as for typing; the next read after those asks as usual).
    func conversationChanged() {
        if compositionBusy || autocorrect?.busy == true || autocorrect?.isChoosing == true { return }
        if directCommandStart() != nil || emojiGhost != nil || autocorrect?.isOfferingFix == true { return }
        send(.conversationChanged)
    }

    /// ⌃Tab: request a suggestion now for the current field, even inside an Escape pause.
    func forceActivate() {
        clearEmoji()
        send(.forceActivate)
    }

    // MARK: Session plumbing

    /// Dictation started listening (`dictationHolds`): a ghost, an emoji or a fix waiting to be made
    /// goes now, not at the next read.
    func holdForDictation() {
        rewriteTimer?.cancel()
        autocorrect?.pauseForDictation()
        clearEmoji()
        send(.blocked)
    }

    func send(_ event: SessionEvent) {
        if let hint = heldBackHint, !Self.keepsHeldBackHint(event, hint) { clearHeldBackHint() }
        let commands = session.handle(event, now: .now)
        // A suggestion drawn over the placeholder replaced it.
        if commands.contains(where: { if case .present = $0 { true } else { false } }) { heldBackHint = nil }
        if DrawDebugLog.isEnabled, case .accept = event {
            DrawDebugLog.note("session accept -> \(commands.map { String(describing: $0).prefix(24) })")
        }
        if commands.contains(where: { if case .present = $0 { true } else { false } }) { lastGhostShow = .now }
        if commands.contains(.hide) {
            lastGhostHide = .now
            lastHideReason = Self.eventName(event)
        }
        commands.forEach(execute)
        updateRepublisher()
    }

    // MARK: Held-back placeholder

    /// After request `context`'s suggestion was hidden for low confidence: a blurred placeholder at
    /// the caret, if switched on and the field still holds what the request was made from.
    /// `shortfall`: how far below the floor the hidden guess was; the further, the blurrier.
    func showHeldBackHint(for context: TextContext, shortfall: Float?) {
        guard settings().experimentalHeldBackHint, context.metadata.surface != .shell,
              !HeldBackFit.afterSentenceEnd(context.before),
              session.visibleGhost == nil, emojiGhost == nil,
              let latest = latestContext, latest.context.field == context.field, latest.context.before == context.before,
              let placed = latestPlacedGeometry, placed.field == context.field,
              !CaretPlacement.isNowhere(placed.geometry) else { return }
        // Already up for this text: drawing it again would restart its fade.
        if let hint = heldBackHint, hint.field == context.field, hint.before == context.before { return }
        let policy = policy(bundleID: context.app.bundleID, urlHost: context.urlHost)
        // Auto start: not during the line's first three words, where the early floors hold back most guesses.
        guard !HeldBackFit.inAutoEarlyWords(context.before, surface: context.metadata.surface,
                                            startSetting: policy.minWordsBeforeSuggesting
                                                ?? settings().minWordsBeforeSuggesting) else { return }
        var presentation = effectPresentation(HunchSettings.heldBackPlaceholders[0], context: context,
                                              geometry: placed.geometry)
        // The presenter picks one that fits the room left on the line.
        presentation.heldBackChoices = HunchSettings.heldBackPlaceholders
        // Inline at the caret only: never on a card (a blurred box drawn over the field, Discord
        // 2026-12-13), and never over the field's own text mid-line.
        guard chooseMode(placed.geometry, field: context.field, caretAtLineEnd: context.caretAtLineEnd,
                         policy: policy) == .inline,
              !HeldBackFit.coversText(after: context.after, caretAtLineEnd: context.caretAtLineEnd, card: false)
        else { return }
        presentation.heldBack = settings().heldBackHintLook.forShortfall(shortfall)
        presenter.present(presentation)
        heldBackHint = (context.field, context.before)
    }

    /// The placeholder stays while the field holds the same text (a re-read, a tick, a result
    /// that draws over it anyway); anything else takes it away.
    private static func keepsHeldBackHint(_ event: SessionEvent, _ hint: (field: FieldID, before: String)) -> Bool {
        switch event {
        case .context(let context, _, _, _, _): context.field == hint.field && context.before == hint.before
        case .result, .partial, .republishTick, .alternatives: true
        default: false
        }
    }

    private func clearHeldBackHint() {
        guard heldBackHint != nil else { return }
        heldBackHint = nil
        if session.visibleGhost == nil, emojiGhost == nil { presenter.hide() }
    }

    /// The event's case name only (never its text).
    private static func eventName(_ event: SessionEvent) -> String {
        switch event {
        case .context: "context"
        case .blocked: "blocked"
        case .focusLost: "focusLost"
        case .result: "result"
        case .partial: "partial"
        case .accept: "accept"
        case .insertFinished: "insertFinished"
        case .insertLost: "insertLost"
        case .escape: "escape"
        case .editBehindCaret: "editBehindCaret"
        case .characterTyped: "characterTyped"
        case .forceActivate: "forceActivate"
        case .conversationChanged: "conversationChanged"
        case .mouseDown: "mouseDown"
        case .secureInputChanged: "secureInput"
        case .republishTick: "republishTick"
        case .cycleAlternative: "cycleAlternative"
        case .alternatives: "alternatives"
        }
    }

    private func execute(_ command: SessionCommand) {
        switch command {
        case .present(let ghost):
            let policy = policy(bundleID: ghost.app.bundleID, urlHost: ghost.urlHost)
            draw(ghost, policy: policy)
            publish(ghost, policy: policy)
            keyboard.setAcceptTapEnabled(true)
        case .republish(let ghost):
            publish(ghost, policy: policy(bundleID: ghost.app.bundleID, urlHost: ghost.urlHost))
        case .hide:
            presenter.hide()
            if styleTagField == nil { styleTag(nil, nil) }  // kept up while stepping through styles
            arbiter.publish(nil)
            keyboard.setAcceptTapEnabled(false)
        case let .holdAccept(field, app, urlHost):
            let publishHold = { [weak self] in
                guard let self else { return }
                let policy = self.policy(bundleID: app.bundleID, urlHost: urlHost)
                let shell = self.latestSurface == .shell
                var snapshot = ArbiterSnapshot(field: field, hasGhost: true, publishedAt: mach_absolute_time(),
                                               tabAllowed: self.tabAllowed && !shell, holdOnly: true,
                                               shellKeys: shell, wordKey: policy.acceptWordKey,
                                               fullKey: policy.acceptFullKey)
                snapshot.burstOnly = !self.session.holdIsForEdit
                self.arbiter.publish(snapshot)
            }
            publishHold()
            keyboard.setAcceptTapEnabled(true)
            holdReleaser?.cancel()
            holdReleaser = Task { [weak self] in
                // An autocorrect edit still running: keep owning the accept keys until it is read back.
                // The pass after it was read back publishes once more, covering the wait for its suggestion.
                while let self, self.session.isHoldingForEdit(now: .now) {
                    try? await Task.sleep(for: Self.republishInterval)
                    guard !Task.isCancelled else { return }
                    guard self.session.visibleGhost == nil, self.emojiGhost == nil else { return }
                    publishHold()
                }
                try? await Task.sleep(for: SuggestionSession.acceptHold + .milliseconds(100))
                guard !Task.isCancelled, let self, self.session.visibleGhost == nil, self.emojiGhost == nil
                else { return }
                // The hold expired with nothing shown: stop consuming keys.
                self.keyboard.setAcceptTapEnabled(false)
            }
        case let .requestAlternatives(id, context):
            fetchAlternatives(id: id, context: context)
        case .cancelRequest:
            inflight?.cancel()
            inflight = nil
            // Escape, focus leaving or new text: the alternatives for the old ghost aren't wanted either
            // (they would keep the model busy, and an answer for the old text is dropped anyway).
            alternativesTask?.cancel()
            alternativesTask = nil
            for task in lateRequests.values { task.cancel() }
            lateRequests = [:]
        case let .request(id, context, _):
            startRequest(id: id, context: context)
        case let .insert(text, app, urlHost):
            lastAcceptAt = .now
            lastAccepted = latestBefore.map { ($0.field, $0.before + text) }
            newAppChip.noteAccepted(bundleID: app.bundleID, urlHost: urlHost)
            learning?.noteAccepted(text)
            outcomes.noteAccepted(text)
            let preBefore = latestBefore
            insertVerifier?.cancel()
            let policy = policy(bundleID: app.bundleID, urlHost: urlHost)
            let inserter = self.inserter
            Task { [weak self] in
                let outcome = await inserter.insert(text, into: app, mode: policy.insertion,
                                                    chunkSize: policy.injectionChunkSize ?? 16,
                                                    workarounds: policy.insertionWorkarounds)
                DrawDebugLog.note("insert len=\(text.count) outcome=\(outcome)")
                if case .failed = outcome {
                    self?.send(.insertFinished(success: false))
                } else {
                    self?.send(.insertFinished(success: true))
                    self?.verifyInsert(text, app: app, urlHost: urlHost, field: preBefore?.field,
                                       preBefore: preBefore?.before)
                }
                self?.releaseAcceptKeysIfDone()
            }
        }
    }

    func draw(_ ghost: GhostState, policy: AppPolicy) {
        var ghost = ghost
        // Nowhere when its request was read, but the line may have been found since (a bottom line
        // found on screen while the suggestion was on its way, Discord 2026-12-13): placed again
        // from the field's latest read, as `redrawPlaced` does for a ghost already up.
        if CaretPlacement.isNowhere(ghost.geometry), let latest = latestContext, latest.context.field == ghost.field,
           latestBefore?.field == ghost.field, latestBefore?.before == latest.context.before {
            ghost.geometry = placedGeometry(latest.geometry, context: latest.context)
        }
        // A caret that is nowhere (off every display, or a Docs line not found yet): no ghost at
        // all, rather than a card in a screen corner.
        if CaretPlacement.isNowhere(ghost.geometry) {
            hiddenForNoCaret = ghost.field
            mirrorShown = false
            presenter.hide()
            return
        }
        hiddenForNoCaret = nil
        var mode = chooseMode(ghost.geometry, field: ghost.field, caretAtLineEnd: ghost.caretAtLineEnd,
                              policy: policy)
        if mode == .mirror, session.acceptedTextLanding {
            // Accepted text the field hasn't shown yet: a mirror would redraw the line without it.
            // The host's own line shows until the text lands and the next context redraws.
            mirrorShown = false
            presenter.hide()
            if styleTagField == nil { styleTag(nil, nil) }  // kept up while stepping through styles
            return
        }
        let key = TextCalibrator.key(for: ghost)
        let measured = key.flatMap(calibrator.calibration(for:))
        let mirror = mode == .mirror ? mirrorContent(field: ghost.field, geometry: ghost.geometry, measured: measured) : nil
        if mode == .mirror, mirror == nil { mode = .card }
        mirrorShown = mode == .mirror
        if DrawDebugLog.isEnabled {
            DrawDebugLog.note("ghost field=\(ghost.field.pid)/\(ghost.field.elementHash)/\(ghost.field.generation) app=\(ghost.app.bundleID) "
                + "key=\(key.map { "h\($0.caretHeight) s\($0.fontSize)" } ?? "nil") calibrated=\(measured != nil) "
                + "thisSession=\(key.map(calibrator.measuredThisSession) ?? false)")
        }
        let onLine = mode == .inline || mode == .mirror
        // The face and size decided from the measurement, shared with the reader (next reads carry
        // it) and applied to this draw right away.
        var geometry = ghost.geometry
        if let measured {
            FaceChoiceBook.shared.set(measured.faceChoice,
                                      for: .init(bundleID: ghost.app.bundleID, pointSize: geometry.font?.pointSize,
                                                 fontTag: FaceChoiceBook.fontTag(geometry.font)))
            geometry.font = FaceChoiceBook.shared.apply(to: geometry.font, bundleID: ghost.app.bundleID)
        }
        var presentation = GhostPresentation(text: ghost.remaining, geometry: geometry, mode: mode,
                                             measuredBaseline: onLine ? measured?.baselineAboveCaretBottom : nil,
                                             measuredXHeight: measured?.hostXHeight, tweaks: GhostTweaks(policy),
                                             mirror: mirror)
        presentation.drawnXHeights = measured?.faceXHeights ?? [:]
        presentation.measuredAtSize = measured?.measuredAtSize
        presentation.appID = ghost.app.bundleID
        // Accepted words still landing: the rest of the ghost goes after them, where the caret will
        // be once the host draws them, not over them at the old caret until the next read (Discord,
        // 2026-12-12: a two-frame overlap, then a jump right on every Tab).
        let landing = session.landingText
        if mode == .inline, !landing.isEmpty, !landing.contains(where: \.isNewline),
           let shift = presenter.textWidth(landing, presentation) {
            presentation.geometry.caretRect.origin.x += shift
        }
        presenter.present(presentation)
        styleTag(styleTagNames(for: ghost), geometry.caretRect)
        // A saved measurement is drawn with right away and still re-measured once per session (twice
        // when a size correction needs confirming).
        if let key, calibrator.wantsMeasuring(key), onLine, screenOn(policy) {
            calibrator.calibrate(ghost, key: key)
        }
    }

    /// An inline presentation of `text` at `geometry`'s caret, drawn the way a suggestion there would
    /// be (measured face and baseline, the app's tweaks and own look), for dictation's effect.
    func effectPresentation(_ text: String, context: TextContext, geometry: CaretGeometry) -> GhostPresentation {
        let policy = policy(bundleID: context.app.bundleID, urlHost: context.urlHost)
        let measured = TextCalibrator.key(bundleID: context.app.bundleID, geometry: geometry)
            .flatMap(calibrator.calibration(for:))
        var geometry = geometry
        if measured != nil {
            geometry.font = FaceChoiceBook.shared.apply(to: geometry.font, bundleID: context.app.bundleID)
        }
        var p = GhostPresentation(text: text, geometry: geometry, mode: .inline,
                                  measuredBaseline: measured?.baselineAboveCaretBottom,
                                  measuredXHeight: measured?.hostXHeight, tweaks: GhostTweaks(policy))
        p.appID = context.app.bundleID
        return p
    }

    /// The chooser with the latest context's selection and marked text for this field (an input
    /// method's composition counts as marked text even where the host doesn't mark it).
    func chooseMode(_ geometry: CaretGeometry, field: FieldID, caretAtLineEnd: Bool,
                    policy: AppPolicy) -> GhostMode {
        let state = latestEditState?.field == field ? latestEditState : nil
        return modeChooser.mode(for: geometry, caretAtLineEnd: caretAtLineEnd, preference: policy.overlay,
                                hasSelection: state?.hasSelection ?? true,
                                hasMarkedText: (state?.hasMarkedText ?? true) || composition.composing)
    }

    /// Mirror mode's line: the caret's line in the field's latest text, where it starts, and its
    /// background (the host's report, else the calibration strip's sample; else the presenter
    /// derives one). Nil when the latest text is another field's or the line start is unknown.
    func mirrorContent(field: FieldID, geometry: CaretGeometry, measured: TextCalibration?) -> MirrorContent? {
        guard let latest = latestBefore, latest.field == field, let startX = geometry.lineStartX else { return nil }
        return MirrorContent(lineBefore: MirrorLayout.lastLine(of: latest.before), lineStartX: startX,
                             backgroundColor: geometry.font?.backgroundColor ?? measured?.backgroundColor)
    }

    /// Takes the mirror down at once, before anything is typed into the host: the host's line then
    /// shows exactly as the host drew it.
    private func tearDownMirror() {
        guard mirrorShown else { return }
        mirrorShown = false
        presenter.hide()
    }

    // MARK: Fields with no text positions

    /// Screen context in effect in `policy`'s app: the Screen switch on and the app not turned off,
    /// or the app turned On itself (`AppPolicy.screenContextOn`). Every screen capture here checks it.
    func screenOn(_ policy: AppPolicy) -> Bool {
        policy.screenContextOn(globally: settings().screenContextEnabled)
    }

    /// The caret for drawing dictation's effect (`CaretLocator.effectGeometry`).
    func effectGeometry(_ geometry: CaretGeometry, context: TextContext) -> CaretGeometry {
        caretLocator.effectGeometry(geometry, context: context)
    }

    private func placedGeometry(_ geometry: CaretGeometry, context: TextContext) -> CaretGeometry {
        caretLocator.placedGeometry(geometry, context: context)
    }

    private static func isDocsBox(_ geometry: CaretGeometry, context: TextContext) -> Bool {
        CaretLocator.isDocsBox(geometry, context: context)
    }
    // MARK: New-app chip

    /// The new-app chip (`NewAppChipController`); its hooks are set by the app delegate.
    let newAppChip = NewAppChipController()

    /// A suggestion or fix showed up in the field the user is in: the chip, if its place has one pending.
    func showNewAppChipIfNeeded() {
        guard let (context, raw) = latestContext, !hints.isDocsBrailleShowing, !screenCard.isShowing else { return }
        newAppChip.trigger(context, geometry: raw, policy: policy(bundleID: context.app.bundleID, urlHost: context.urlHost))
    }

    /// A fix went in (+1) or was taken back (−1) in `field`.
    private func noteFixMoment(_ delta: Int, field: FieldID) {
        guard let context = latestContext?.context, context.field == field else { return }
        newAppChip.noteFix(delta, bundleID: context.app.bundleID, urlHost: context.urlHost)
        if delta > 0 { showNewAppChipIfNeeded() }
    }

    // MARK: Screen card

    /// The Screen card (`ScreenCardController`); its hooks are set by the app delegate.
    let screenCard = ScreenCardController()

    // MARK: Hints

    /// The one-time style keys and Docs braille hints (`FloatingHints`).
    let hints: FloatingHints

    /// Focus left every field Hunch serves (blocked, secure, or gone): the floating cards that point at a
    /// field go too, the braille card's key steps stop, and the Docs scroll watch ends.
    private func hideFloatingCards() {
        hints.hideAll()
        caretLocator.watchDocsScroll(false)
    }

    /// Redraws a visible ghost in `field` with the caret from the current anchor (or without one).
    private func redrawPlaced(field: FieldID) {
        guard var visible = session.visibleGhost, visible.field == field,
              let raw = latestRawGeometry, raw.field == field,
              let before = latestBefore, before.field == field else { return }
        let context = TextContext(app: visible.app, field: field, urlHost: visible.urlHost, before: before.before,
                                  after: "", caretAtLineEnd: visible.caretAtLineEnd, contentSignature: 0)
        visible.geometry = placedGeometry(raw.geometry, context: context)
        let policy = policy(bundleID: visible.app.bundleID, urlHost: visible.urlHost)
        draw(visible, policy: policy)
        // A ghost that just got (or lost) a caret: its keys follow what is on screen now.
        publish(visible, policy: policy)
    }

    func publish(_ ghost: GhostState, policy: AppPolicy) {
        // The local engine can always produce alternatives (fetched on demand); other engines may not.
        let supported = engine(policy)?.kind == .local
        let exhausted = noAlternativesFor?.field == ghost.field && noAlternativesFor?.before == latestBefore?.before
        let shell = latestSurface == .shell
        guard hiddenForNoCaret != ghost.field else {
            // Drawn nowhere: no keys belong to it until a caret is found (`redrawPlaced`).
            arbiter.publish(ArbiterSnapshot(field: ghost.field, hasGhost: false, publishedAt: mach_absolute_time(),
                                            tabAllowed: false, alternativesAvailable: false, shellKeys: false,
                                            wordKey: policy.acceptWordKey, fullKey: policy.acceptFullKey))
            return
        }
        var snapshot = ArbiterSnapshot(field: ghost.field, hasGhost: true, publishedAt: mach_absolute_time(),
                                       tabAllowed: tabAllowed && !shell,
                                       alternativesAvailable: supported && !exhausted && !shell,
                                       shellKeys: shell, wordKey: policy.acceptWordKey, fullKey: policy.acceptFullKey)
        if !shell {
            let usable = !SuggestionStyleRing.usable(settings().suggestionStyles).isEmpty
            snapshot.styleNextAvailable = usable
            snapshot.stylePreviousAvailable = usable
        }
        arbiter.publish(snapshot)
    }

    /// Keeps the arbiter snapshot fresh while a ghost is visible; stops once it hides.
    private func updateRepublisher() {
        if session.visibleGhost == nil {
            republisher?.cancel()
            republisher = nil
        } else if republisher == nil {
            republisher = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: Self.republishInterval)
                    guard !Task.isCancelled, let self else { return }
                    self.send(.republishTick)
                }
            }
        }
    }

    /// A plain Tab reached the app: why Hunch didn't take it (flags and times only, never text).
    private func logTabPassed() {
        guard PromptDebugLog.isEnabled else { return }
        let now = ContinuousClock.now
        let sinceHide = lastGhostHide.map { "\(Self.ms(since: $0))" } ?? "-"
        let sinceShow = lastGhostShow.map { "\(Self.ms(since: $0))" } ?? "-"
        Self.perf("tab passed to app: ghost=\(session.visibleGhost != nil) emoji=\(emojiGhost != nil) "
                  + "hold=\(session.isHoldingAccept(now: now)) editHold=\(session.isHoldingForEdit(now: now)) "
                  + "autocorrectBusy=\(autocorrect?.busy == true) choosing=\(autocorrect?.isChoosing == true) "
                  + "tabAllowed=\(tabAllowed) msSinceShow=\(sinceShow) msSinceHide=\(sinceHide) "
                  + "lastHide=\(lastHideReason)")
    }

    func policy(bundleID: String, urlHost: String?) -> AppPolicy {
        policies.resolve(bundleID: bundleID, urlHost: urlHost).policy
    }
}
