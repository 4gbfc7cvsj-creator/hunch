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
    private let engine: (AppPolicy) -> (any CompletionEngine)?
    private let keyboard: any KeyboardMonitoring
    private let arbiter: any AcceptanceArbitrating
    private let presenter: any GhostPresenting
    private let modeChooser: any GhostModeChoosing
    private let inserter: any TextInserting
    private let policies: any AppPolicyResolving
    private let settings: () -> HunchSettings
    private lazy var evalCapture = EvalCaptureRecorder(isEnabled: { [settings] in settings().debugLogging })
    /// Live acceptance log, on with debug logging.
    private lazy var outcomes: OutcomeLog = {
        let log = OutcomeLog(isEnabled: { [settings] in settings().debugLogging }, settings: settings)
        TypingSampleLog.fixReport = { [weak log] report, app, surface in log?.noteFixes(report, app: app, surface: surface) }
        return log
    }()
    private let noteTyping: () -> Void
    private let setEditableFocus: (Bool) -> Void
    private let screen: ScreenContextController?
    private let requestFreshContext: () -> Void
    private let learning: LearningController?
    private let clipboard: ClipboardContextController?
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

    /// Replacement mode (emoji triggers and autocorrect): the text just before the caret should be
    /// replaced rather than continued. Shown and accepted outside the model session; Tab deletes
    /// `deleteCount` characters and types `replacement`.
    private struct ReplacementGhost {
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
    private var emojiGhost: ReplacementGhost?
    /// The pick list under the caret (`:` emoji search, `/` macro names; job 130): one ghost per row,
    /// the highlighted one is `emojiGhost`. Up/Down move it, Tab takes it, Esc closes.
    private struct PickList {
        var rows: [PickRow]
        var ghosts: [ReplacementGhost]
        var selected = 0
        let caretAtLineEnd: Bool
    }
    private var pickList: PickList?
    /// GIF search (`/gif cats`): the grid under the caret and what went out to KLIPY.
    private lazy var gifSearch: GIFSearchController = {
        let controller = GIFSearchController(consent: { [settings] in settings().macros.gifsAllowed })
        controller.onChange = { [weak self] in self?.redrawGIF() }
        controller.panel.onPick = { [weak self] index in self?.pickGIF(at: index) }
        return controller
    }()
    /// The user answered GIF search's first-use question (Tab: allow; Esc: not now). Saves the setting.
    var onGIFConsent: ((Bool) -> Void)?
    /// Synonyms and antonyms (`/syn happy`): the word list under the caret and what went to Datamuse.
    private lazy var wordLookup: WordLookupController = {
        let controller = WordLookupController(consent: { [settings] in settings().macros.synonymsAllowed })
        controller.onChange = { [weak self] in self?.redrawGIF() }
        controller.panel.onPick = { [weak self] index in self?.pickGIF(at: index) }
        return controller
    }()
    /// Exchange rates for currency in unit conversion (cached on disk, fetched once a day when allowed).
    private lazy var currencyRates: CurrencyRatesStore = {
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
    private var currencyAllowedNow = false
    /// The user answered an online lookup's first-use question (currency, synonyms). Saves the setting.
    var onLookupConsent: ((OnlineLookup, Bool) -> Void)?
    private let pickListPanel = PickListPanel()
    /// Autocorrect: a finder built with the current learned words (they change over time).
    private let corrections: (() -> CorrectionFinder)?
    private let learnedWords: (() -> Set<String>)?
    /// The spell check that knows the user's learned words (the Strong pass's guard), with or
    /// without screen context.
    var isMisspelled: (@Sendable (String) -> Bool)?
    /// Field whose prompt was last prewarmed (prefilled without decoding) on focus.
    private var prewarmedField: FieldID?
    /// Shell-command mode in terminals: the user's shell history and what their shell knows.
    private let shellHistory = ShellHistoryFile()
    /// Surface of the latest context: a shell prompt takes Right arrow instead of Tab.
    private var latestSurface: SurfaceKind = .unknown
    private let shellEnvironment = ShellEnvironment()
    private var emojiRepublisher: Task<Void, Never>?
    /// Escape on an emoji ghost: don't offer it again for the same text.
    private var dismissedEmojiBefore: (field: FieldID, before: String)?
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
    private let ownPID = ProcessInfo.processInfo.processIdentifier
    /// Tells when a shown fix was skipped (typed past or Escape), so the word can be learned.
    private var correctionSkips = CorrectionSkipTracker<FieldID>()
    /// Autocorrect catch-up and "Apply Corrections Automatically" (set by the app delegate).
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
            autocorrect?.onEditStarted = { [weak self] in self?.send(.editBehindCaret) }
            autocorrect?.onFixMoment = { [weak self] delta, field in self?.noteFixMoment(delta, field: field) }
        }
    }
    /// The keyboard monitor's recent key presses with their timing ("Apply Corrections Automatically" weighs
    /// swaps and doubles with them), and how to forget them (set by the app delegate).
    var keyTimingSnapshot: (() -> KeyTimingLog)?
    /// Words the user often mistypes ("Apply Corrections Automatically"), set on each finder copy.
    var slipProfileSnapshot: (() -> SlipProfile?)?
    /// The learned words used in an app (its `AppKey`) or its category, offered as fixes first.
    var learnedHereSnapshot: ((String?) -> Set<String>?)?
    var resetKeyTiming: () -> Void = {}
    /// Dynamic Power Mode is on and currently in Efficiency (set by the app delegate). Autocorrect then
    /// acts like strength Light: spell checker only, no model.
    var isEfficiencyPower: () -> Bool = { false }

    /// Strong strength: the pause before the whole-field rewrite rereads the paragraph.
    private var rewriteTimer: Task<Void, Never>?
    /// A sentence end starts a pass after this short beat instead of the full pause.
    static let rewriteSentenceBeat: Duration = .milliseconds(150)

    /// What autocorrect does for this app now: its strength, capped to Light in Efficiency power mode.
    /// Every autocorrect use of the model goes through `usesModel` here.
    func correctionMode(_ policy: AppPolicy) -> CorrectionMode {
        CorrectionMode.resolve(chosen: policy.autocorrectStrength, efficiency: isEfficiencyPower())
    }
    /// Escape on a correction: don't offer a fix for that word again in this field.
    private var dismissedCorrections: (field: FieldID, words: Set<String>)?
    /// Latest before-caret text per field, to re-check before a replacement deletes anything.
    private var latestBefore: (field: FieldID, before: String)?
    /// The held-back placeholder on screen (Settings → General → Experimental): the field and text it
    /// was shown for. Any change there takes it away.
    private var heldBackHint: (field: FieldID, before: String)?
    /// A fetch for the ghost built from this text came back with no alternatives: Option+Up/Down
    /// then pass through to the app instead of being swallowed.
    private var noAlternativesFor: (field: FieldID, before: String)?
    /// When the last Tab/Option+Tab accept happened: a word just accepted is not "corrected".
    private var lastAcceptAt: ContinuousClock.Instant?
    /// The field and its before-caret text right after the last suggestion went in (`AcceptedText`).
    private var lastAccepted: (field: FieldID, before: String)?
    /// Correction finder cached per learned-word set.
    private var finderCache: (words: Set<String>, finder: CorrectionFinder)?
    /// Selection and marked text in the latest context per field: a mirror needs neither.
    private var latestEditState: (field: FieldID, hasSelection: Bool, hasMarkedText: Bool)?
    /// The last draw asked for a mirror (it covers the host's line until hidden).
    private var mirrorShown = false

    private var session = SuggestionSession()
    private var inflight: Task<Void, Never>?
    /// The request `inflight` runs, once it has reached the model (past the typing pause).
    private var inflightAtModel: RequestID?
    /// Superseded requests left running at the model: the session may still show their result
    /// when the text typed since is the start of it.
    private var lateRequests: [UInt64: Task<Void, Never>] = [:]
    /// Streamed ghosts per request (perf.log only): when the model started on it, when the first
    /// words showed, and the last text shown before the final result.
    private var streams: [UInt64: (start: ContinuousClock.Instant, first: Duration?, last: String?)] = [:]
    private var republisher: Task<Void, Never>?
    private var holdReleaser: Task<Void, Never>?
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

    /// Screen-measured baseline/x-height per line style (app + caret height + font size).
    /// One line style in one app: chat boxes get a new field identity per message, so keying by
    /// field would start every message unmeasured.
    private typealias CalibrationKey = CalibrationStore.Key
    private let calibrationProbe = TextCalibrationProbe()
    /// Measured in this session. Saved measurements (`calibrationStore`) are used until then.
    private var calibrations: [CalibrationKey: TextCalibration] = [:]
    private let calibrationStore: CalibrationStore
    private var calibrationAttempts: [CalibrationKey: CalibrationRetry] = [:]
    /// Line styles whose last measurement suggested a size correction not yet confirmed: measured
    /// once more this session.
    private var confirmingSize: Set<CalibrationKey> = []
    private var calibrating: Task<Void, Never>?

    /// Fields that report no text positions (Chrome's address bar): where the typed line was found
    /// on screen, so the caret can be placed after it (`TypedTextLocator`), per app and field height.
    private let textLocator = TypedTextLocator()
    private typealias AnchorKey = TypedAnchorStore.Key
    private var typedAnchors: TypedAnchorBook<AnchorKey>
    /// Anchors kept across launches; updated whenever the one in use changes.
    private let anchorStore: TypedAnchorStore
    private var locating: Task<Void, Never>?
    /// The last look per field, successful or not: re-checked at most this often while typing.
    private var lastLocate: (field: FieldID, at: ContinuousClock.Instant)?
    static let relocateInterval: Duration = .milliseconds(1500)
    /// The last look's caret per field (`TypedCaret`), which places it until typing moves it past
    /// what the look can say (the field rewraps, the caret runs past the line's end). In memory only.
    private var liveCaret: (field: FieldID, caret: TypedCaret)?
    /// Looks in a row that found nothing, and for which field: `liveCaret` is dropped at three, and
    /// after a miss the next look waits `relocateInterval` (a field whose text never shows on
    /// screen isn't captured on every keystroke).
    private var lookMisses: (field: FieldID, count: Int)?
    /// When the field's text last changed: a look waits for it to sit still `lookSettle` (hosts
    /// report text before they paint it, and a capture of older text finds nothing).
    private var typedAt: (field: FieldID, text: String, at: ContinuousClock.Instant)?
    static let lookSettle: Duration = .milliseconds(120)
    /// Fewest time between two looks of a field whose caret nothing places.
    static let minimumLookGap: Duration = .milliseconds(150)
    /// The text a missed look was last retried for (once per text), and after how long.
    private var lookRetry: (field: FieldID, text: String)?
    static let lookRetryDelay: Duration = .milliseconds(300)
    private var lookPending = false
    /// Google Docs (`DocsCanvas`): where the caret's line was found on screen, per field.
    private let docsLocator = DocsCaretLocator()
    private var docsAnchor: (field: FieldID, anchor: DocsLineAnchor)?
    /// The field last read holding a spreadsheet formula, so the skip is logged once per formula.
    private var formulaField: FieldID?
    /// The last read had the host's own suggestion showing, so the skip is logged once per showing.
    private var hostSuggestionLogged = false
    /// The face the last Docs line fitted in (Chrome names none), tried first next time.
    private var docsFittedFace: FontHint?
    /// The field whose ghost `draw` kept off screen for want of a caret: Tab and the other keys
    /// must not take a suggestion the user can't see.
    private var hiddenForNoCaret: FieldID?
    /// While an anchor holds, the page is looked at again this often anyway (it may have scrolled).
    static let docsRefreshInterval: Duration = .seconds(4)
    /// The latest context's geometry as the reader gave it, before `placedGeometry`.
    private var latestRawGeometry: (field: FieldID, geometry: CaretGeometry)?
    /// The same after `placedGeometry`: where the ghost goes (dynamic length's room is measured from it).
    private var latestPlacedGeometry: (field: FieldID, geometry: CaretGeometry)?
    /// The focused field's last read, until focus leaves or is blocked (write for me starts from it).
    private(set) var latestContext: (context: TextContext, geometry: CaretGeometry)?
    /// The latest read, only while suggestions are on for its app: a field read just for autocorrect
    /// (suggestions off) is not material for Write for me.
    var latestSuggestionContext: (context: TextContext, geometry: CaretGeometry)? {
        guard let latest = latestContext, settings().enabled,
              policy(bundleID: latest.context.app.bundleID, urlHost: latest.context.urlHost).enabled else { return nil }
        // Docs: the caret found on screen (write-for-me opens there), not the hidden box at the page's top.
        if Self.isDocsBox(latest.geometry, context: latest.context), let placed = latestPlacedGeometry,
           placed.field == latest.context.field, !Self.isNowhere(placed.geometry) {
            return (latest.context, placed.geometry)
        }
        return latest
    }
    /// The latest read for an insert waiting on the field (Write for me's draft, an Ask answer, a model
    /// command's result): also where only macros are on, since they work with suggestions off.
    var latestInsertContext: TextContext? {
        guard let latest = latestContext?.context,
              InsertReadGate.allows(settings: settings(),
                                    policy: policy(bundleID: latest.app.bundleID, urlHost: latest.urlHost))
        else { return nil }
        return latest
    }
    /// Why focus was last blocked, while it still is (for dictation's privacy check).
    private var latestBlock: (reason: BlockReason, app: AppIdentity?)?
    /// The Docs box last logged as skipped for having no screen context (one log line per field).
    private var docsNoScreenLogged: FieldID?

    /// Wait before asking the model: the typing pause from Settings (0...1000 ms; 0 = none).
    private var requestDelay: Duration {
        .milliseconds(min(max(settings().suggestionPauseMs, 0), 1000))
    }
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
        self.calibrationStore = calibrationStore
        self.anchorStore = anchorStore
        self.typedAnchors = TypedAnchorBook(anchors: anchorStore.anchors)
        self.notePlaceUsed = notePlaceUsed
        self.inputMethodKind = inputMethodKind
        self.learnedWords = learnedWords
        self.corrections = corrections
        self.clipboard = clipboard
        self.requestFreshContext = requestFreshContext
        self.learning = learning
        self.engine = engine
        self.keyboard = keyboard
        self.arbiter = arbiter
        self.presenter = presenter
        self.modeChooser = modeChooser
        self.inserter = inserter
        self.policies = policies
        self.settings = settings
        self.noteTyping = noteTyping
        self.setEditableFocus = setEditableFocus
        self.screen = screen
        clipboard?.focus = { [weak self] frontmost in self?.clipboardFocus(frontmost: frontmost) }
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
            watchDocsScroll(Self.isDocsBox(rawGeometry, context: context))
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
                screenContext: settings().screenContextEnabled && policy.screenContextAllowed)
            if !docsAllowed, docsNoScreenLogged != context.field {
                Self.perf("skip: docs needs screen context app=\(context.urlHost ?? context.app.bundleID)")
            }
            docsNoScreenLogged = docsAllowed ? nil : context.field
            let suggestionsOn = settings().enabled && policy.enabled && docsAllowed
            if suggestionsOn { learnEmptyFieldStart(context, geometry: rawGeometry) }
            // Only where suggestions are on: Safari (Private by default) gets no Docs hint.
            showDocsBrailleHintIfNeeded(context, geometry: rawGeometry, suggestionsOn: suggestionsOn)
            // Typing in an app or site lists it in Settings → Apps.
            if !context.before.isEmpty { notePlaceUsed(context) }
            newAppChip.noteContext(context, geometry: rawGeometry)
            if suggestionsOn { screen?.noteContext(context, geometry: geometry, policy: policy) }
            autocorrect?.preContext(context)
            if suggestionsOn {
                // The tone the newest request read here: typing in a formal conversation doesn't count
                // toward shorthand habits.
                let known = shorthandTone?.field == context.field ? shorthandTone : nil
                learning?.noteContext(context, countsShorthand: ShorthandGate.countsTyping(
                    threadTone: known?.tone, pickedStyleID: known?.styleID))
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
            if !suggestionsOn, !shell, correctionMode(policy).usesModel, autocorrect?.fixesAutomatically(policy) == true {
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
            if context.hostSuggestionShowing, !hostSuggestionLogged {
                Self.perf("skip: host suggestion showing app=\(context.urlHost ?? context.app.bundleID)")
            }
            hostSuggestionLogged = context.hostSuggestionShowing
            prewarmIfNewField(context, policy: policy)
            locateTypedTextIfNeeded(context, geometry: rawGeometry, policy: policy)
            send(.context(context, geometry, midLineEnabled: policy.midLineEnabled,
                          minWords: shell ? 0 : HunchSettings.requiredWords(
                              start: policy.minWordsBeforeSuggesting ?? settings().minWordsBeforeSuggesting)))
        case .blocked(let reason, let app):
            if directCommandStart() != nil { cancelDirectCommand() }
            newAppChip.noteBlocked(app: app)
            latestContext = nil
            latestBlock = (reason, app)
            onBlocked(reason, app)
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
            send(.blocked)
        case .focusLost:
            if directCommandStart() != nil { cancelDirectCommand() }
            latestContext = nil
            latestBlock = nil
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
            send(.focusLost)
        }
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

    // MARK: Composition

    private var tabBlockedByComposition: Bool { composition.composing && composition.hasPhoneticSymbols }

    private var tabAllowed: Bool { !tabBlockedByComposition }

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
        }
    }

    /// After an accept insert: the field should show the inserted text before the caret. When it
    /// still shows exactly what it showed before the insert, the host dropped the text; give the
    /// ghost back. Anything unclear (the user typed on, a different field) restores nothing.
    private func verifyInsert(_ text: String, field: FieldID?, preBefore: String?) {
        insertVerifier?.cancel()
        guard let field, let preBefore else { return }
        insertVerifier = Task { [weak self] in
            let deadline = ContinuousClock.now + Self.insertVerifyTimeout
            while ContinuousClock.now < deadline {
                self?.requestFreshContext()
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, let self else { return }
                guard let latest = self.latestBefore, latest.field == field else { return }
                if latest.before.suffix(text.count + 40).contains(text) { return }
            }
            guard !Task.isCancelled, let self, let latest = self.latestBefore,
                  latest.field == field, latest.before == preBefore else { return }
            DrawDebugLog.note("insert lost len=\(text.count): field unchanged after verify window")
            self.send(.insertLost(text))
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

    /// The tone and picked style the newest suggestion request saw, for the field it was for: they turn
    /// "Allow chat shorthand" off in a formal conversation (`ShorthandGate`). Nil until a request runs.
    private var shorthandTone: (field: FieldID, tone: ThreadTone?, styleID: String?)?

    /// Whether this request's suggestion may use the user's own chat shorthand: "Use my chat shorthand" on,
    /// learning allowed here, a chat screen and the conversation clearly casual.
    /// Reads the tone `makeRequest` just stored for the field.
    private func shorthandSwaps(policy: AppPolicy, context: TextContext) -> Bool {
        guard settings().learning.enabled,
              CodeSurfaceRules.learningAllowed(policy: policy, surface: context.metadata.surface) else { return false }
        let known = shorthandTone?.field == context.field ? shorthandTone : nil
        return ShorthandGate.suggestionsSwap(settingOn: settings().suggestionsUseChatShorthand,
                                             isChat: context.metadata.surface == .chat,
                                             threadTone: known?.tone, pickedStyleID: known?.styleID)
    }

    /// Whether autocorrect leaves chat shorthand alone in `field`: the setting (global and per app), turned
    /// off where the newest request read the conversation as formal or saw the Formal style picked.
    private func shorthandOutcome(policy: AppPolicy, field: FieldID) -> ShorthandGate.Outcome {
        let known = shorthandTone?.field == field ? shorthandTone : nil
        return ShorthandGate.decide(settingAllows: settings().autocorrectLeaveChatShorthand && policy.leavesChatShorthand,
                                    threadTone: known?.tone, pickedStyleID: known?.styleID)
    }

    /// The tone of the conversation around `context`, with the field's own text as the user's draft (nil when
    /// neither the screen nor the draft gives a clear tone),
    /// how it was reached, and the conversation it is kept under (nil: this field only).
    private func threadToneReading(for context: TextContext, screen excerpt: String?)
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
    private func toneDiagnostic(_ tone: (reading: ThreadToneReading, conversation: String?), context: TextContext,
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

    /// A word was picked in the menu under a fixed word (the typed word reverts it).
    func changeMarkedFix(id: Int, to word: String, settle: Bool) {
        let context = latestContext?.context
        autocorrect?.changeMarked(id: id, to: word, settle: settle, field: context?.field, app: context?.app,
                                  policy: context.map { policy(bundleID: $0.app.bundleID, urlHost: $0.urlHost) })
    }

    /// What the menu under a fixed word offers: the other words the finder sees for the typed word
    /// in this field's context.
    func fixChoices(id: Int) -> FixChoices? {
        guard let autocorrect, let context = latestContext?.context else { return nil }
        let policy = policy(bundleID: context.app.bundleID, urlHost: context.urlHost)
        let finder = corrections.map { cachedFinder($0, policy: policy, field: context.field,
                                                    bundleID: context.app.bundleID, urlHost: context.urlHost) }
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
    private func dismissStyleTag() {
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
    private func style(for context: TextContext) -> SuggestionStyle? {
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

    /// ⌃Tab: request a suggestion now for the current field, even inside an Escape pause.
    func forceActivate() {
        clearEmoji()
        send(.forceActivate)
    }

    // MARK: Prewarm

    /// On focusing a new field, prefill its prompt in the background (no decoding), so the first
    /// suggestion, which often waits for the minimum word count, starts from a warm cache and a
    /// model released while idle reloads early. Uses the current request id, so the session's
    /// next real request (a higher id) supersedes it.
    /// `autocorrectOnly`: suggestions are off and autocorrect needs the model (its choices score on
    /// it, `scoreContinuations`); the prompt then holds only the field's own text, like a scoring
    /// request, and no suggestion follows.
    private func prewarmIfNewField(_ context: TextContext, policy: AppPolicy, autocorrectOnly: Bool = false) {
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

    // MARK: Emoji

    private func emojiPreferences(_ s: EmojiSettings) -> EmojiPreferences {
        EmojiPreferences(skinTone: EmojiSkinTone(rawValue: s.skinTone) ?? .none, includeNeutral: s.includeNeutral,
                         gender: EmojiGender(rawValue: s.gender) ?? .neutral)
    }

    /// Shows an emoji ghost when the caret follows a trigger; true when emoji mode took the context.
    /// Emoticons and ":" search follow the app's or site's policy (base: the general emoji setting).
    private func showEmojiIfTriggered(_ context: TextContext, geometry: CaretGeometry, policy: AppPolicy) -> Bool {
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
    /// Macros); true when it took the context. Works with suggestions off. Shells and spreadsheet
    /// formulas only get Ask (their `/` and `=` belong to the command line or the formula).
    private func showMacroIfTriggered(_ context: TextContext, geometry: CaretGeometry, policy: AppPolicy) -> Bool {
        // This app's or category's own kinds and triggers (Apps & Sites → Macros) over Settings → Macros.
        var macroSettings = settings().macros.effective(kinds: policy.macroKinds, triggers: policy.macroTriggers)
        macroSettings.enabled = macroSettings.enabled && (policy.macrosEnabled ?? true)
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
        // Every kind, Ask included, works with suggestions off here (Apps & Sites → Macros decides).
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
    private func redrawGIF() {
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
    private func pickGIF(at index: Int) {
        if let ghost = emojiGhost, ghost.isWords, wordLookup.selectOnPage(index) {
            acceptWords(ghost)
            return
        }
        guard let ghost = emojiGhost, ghost.isGIF, gifSearch.selectOnPage(index) else { return }
        acceptGIF(ghost)
    }

    /// Tab on a word list: allow (first use), or put the picked word in place of `/syn word`.
    private func acceptWords(_ ghost: ReplacementGhost) {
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
        Task {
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
    private func acceptLookupConsent(_ lookup: OnlineLookup, ghost: ReplacementGhost) {
        onLookupConsent?(lookup, true)
        if lookup == .currency {
            currencyAllowedNow = true
            currencyRates.refreshIfStale()
        }
        rerunWaitingMacro(force: true)
    }

    /// Rates arrived (or the question was answered): the macro before the caret shows again, if a
    /// currency ghost still waits in the field the latest read is from.
    private func rerunWaitingMacro(force: Bool = false) {
        guard let ghost = emojiGhost, force || ghost.waitsForRates || ghost.lookupConsent != nil,
              let (context, _) = latestContext, context.field == ghost.field,
              let placed = latestPlacedGeometry, placed.field == context.field else { return }
        let policy = policy(bundleID: context.app.bundleID, urlHost: context.urlHost)
        if !showMacroIfTriggered(context, geometry: placed.geometry, policy: policy) { clearEmoji() }
    }

    /// Tab on GIF search: allow (first use), or put the picked GIF in place of `/gif query`. Tab
    /// while results load does nothing.
    private func acceptGIF(_ ghost: ReplacementGhost) {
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
                    into: ghost.app)
                if case .failed(let reason) = outcome {
                    Self.perf("gif insert: paste failed: \(reason)")
                    inserter.releaseClipboard(restore: true)
                    NSSound.beep()
                    return
                }
                // An image can't be seen in a text read: give the app time to take it, then put the clipboard back.
                try? await Task.sleep(for: .milliseconds(1500))
                inserter.releaseClipboard(restore: true)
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

    /// Autocorrect: the last word before the caret is misspelled → show the fix (word struck through,
    /// correction after it); Tab replaces it. True when correction mode took the context. Follows the
    /// app's or site's policy (base: the general autocorrect setting).
    private func showCorrectionIfMisspelled(_ context: TextContext, geometry: CaretGeometry, policy: AppPolicy) -> Bool {
        guard policy.autocorrectEnabled, let makeFinder = corrections,
              CodeSurfaceRules.replacementsAllowed(surface: context.metadata.surface),
              !context.hasMarkedText, context.selectionLength == 0 else { return false }
        let finder = cachedFinder(makeFinder, policy: policy, field: context.field,
                                  bundleID: context.app.bundleID, urlHost: context.urlHost)
        autocorrect?.fixConfidence = { finder.confidence(typed: $0, fixed: $1) }
        func dismissed(_ word: String) -> Bool {
            dismissedCorrections?.field == context.field
                && dismissedCorrections?.words.contains(word.lowercased()) == true
        }
        // A fast-Tab hold is active (the session knows; the releaser task outlives it).
        let holdingAccept = session.isHoldingAccept(now: .now)
        // Right after a suggestion was taken its words are the model's, not typed: no fixes. Words the
        // user types after it are theirs again (`AcceptedText`); a read that can't be matched to the
        // taken text keeps the old rule (nothing looked at for 2 s).
        let accepted = lastAccepted?.field == context.field ? lastAccepted?.before : nil
        let acceptedCount = accepted.flatMap { AcceptedText.prefixCount(before: context.before, accepted: $0) }
        let typedAfterAccept = accepted.map { AcceptedText.typedAfter(before: context.before, accepted: $0) } ?? false
        let justAccepted = (lastAcceptAt.map { ContinuousClock.now - $0 < .seconds(2) } ?? false) && !typedAfterAccept
        let wordsTyped = geometry.quality >= .derived
            && context.caretAtLineEnd
            && !(dismissedEmojiBefore?.field == context.field && dismissedEmojiBefore?.before == context.before)
            && !justAccepted
            && !holdingAccept
        // Fix automatically on fields read like a document: every word typed is looked at once, also
        // when no read came right after it (fast typing), and fixed behind the caret if need be. An
        // ambiguous word waits for the next one; then the model chooses (it replaces behind the
        // caret, so no caret geometry needed).
        if let autocorrect, autocorrect.fixesAutomatically(policy),
           AutocorrectFollowUp.catchUpSurface(context.metadata.surface) {
            guard !holdingAccept else { return false }
            let took = autocorrect.step(context, policy: policy, checkWords: wordsTyped, settledThrough: acceptedCount,
                                        finding: autoFixFinding(finder, field: context.field),
                                        score: { [weak self] head, continuations in
                await self?.scoreContinuations(context, head: head, continuations: continuations, policy: policy)
            })
            if took { send(.editBehindCaret) }
            return took
        }
        guard wordsTyped else { return false }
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

    /// "Apply Corrections Automatically": what the finder makes of a word, leaving out words dismissed in the field.
    private func autoFixFinding(_ finder: CorrectionFinder, field: FieldID) -> (String) -> CorrectionFinding? {
        let dismissed = dismissedCorrections?.field == field ? (dismissedCorrections?.words ?? []) : []
        return { stem in
            switch finder.finding(before: stem, deferAmbiguous: true) {
            case .fix(let p)? where dismissed.contains(p.misspelled.lowercased()): nil
            case .ambiguous(let t)? where dismissed.contains(t.misspelled.lowercased()): nil
            case let found: found
            }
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

    // MARK: Whole-field rewrite (Strong)

    /// Every read restarts the pause: once the user stops typing for the set time (or right after a
    /// sentence end), the rewrite rereads the paragraph. Strong only: Light and Efficiency power mode
    /// never get here (`rewritesAtPauses`), and only with the local model.
    private func scheduleRewrite(_ context: TextContext, policy: AppPolicy) {
        rewriteTimer?.cancel()
        rewriteTimer = nil
        guard let autocorrect, correctionMode(policy).rewritesAtPauses, autocorrect.fixesAutomatically(policy),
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
                  latest.field == context.field, latest.before == context.before else { return }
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
        options.leavesQuotes = !(policy.fixesQuotes ?? settings().autocorrectFixQuotes)
        // Names and terms on screen are never changed (the finder leaves them alone too).
        options.keptWords = screen?.screenWords(for: context.field, policy: policy).words ?? []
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
    private func replaySkippedRead(expectedBefore: String?) {
        guard let (context, geometry) = latestContext, autocorrect?.busy != true,
              autocorrect?.isChoosing != true else { return }
        if let expectedBefore, !CatchUpPlan.unchanged(before: context.before, originalBefore: expectedBefore) { return }
        handle(.context(context, geometry))
    }

    /// The finder rebuilt only when the learned-word set changes (it indexes those words).
    /// The shorthand switch is per app (gated globally, and off in a formal conversation), so it is set on a
    /// copy for each call (the cache is shared).
    private func cachedFinder(_ make: () -> CorrectionFinder, policy: AppPolicy, field: FieldID,
                              bundleID: String, urlHost: String?) -> CorrectionFinder {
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
        finder.leavesQuotes = !(policy.fixesQuotes ?? settings().autocorrectFixQuotes)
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
        finder.screenWords = screen?.screenWords(for: field, policy: policy) ?? .empty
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

    private func showReplacement(_ ghost: ReplacementGhost, context: TextContext, policy: AppPolicy,
                                 pick: PickList? = nil) {
        drawReplacement(ghost, caretAtLineEnd: context.caretAtLineEnd, policy: policy, pick: pick)
    }

    private func drawReplacement(_ ghost: ReplacementGhost, caretAtLineEnd: Bool, policy: AppPolicy,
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
            ? calibrationKey(bundleID: ghost.app.bundleID, geometry: ghost.geometry).flatMap(calibration(for:)) : nil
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

    private func publishEmoji(policy: AppPolicy) {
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

    private func clearEmoji() {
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

    private func acceptEmoji(_ ghost: ReplacementGhost) {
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
            Task { await pasteMacro(ghost, mode: mode, policy: policy) }
            return
        }
        Task {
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
                                                            workarounds: policy.insertionWorkarounds)
        if case .failed(let reason) = outcome {
            Self.perf("macro paste: insert failed: \(reason)")
            inserter.releaseClipboard(restore: true)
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
        inserter.releaseClipboard(restore: true)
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

    // MARK: Session plumbing

    private func send(_ event: SessionEvent) {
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
    private func showHeldBackHint(for context: TextContext, shortfall: Float?) {
        guard settings().experimentalHeldBackHint, context.metadata.surface != .shell,
              !HeldBackFit.afterSentenceEnd(context.before),
              session.visibleGhost == nil, emojiGhost == nil,
              let latest = latestContext, latest.context.field == context.field, latest.context.before == context.before,
              let placed = latestPlacedGeometry, placed.field == context.field,
              !Self.isNowhere(placed.geometry) else { return }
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
        case .context(let context, _, _, _): context.field == hint.field && context.before == hint.before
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
                self.arbiter.publish(ArbiterSnapshot(field: field, hasGhost: true, publishedAt: mach_absolute_time(),
                                                     tabAllowed: self.tabAllowed && !shell, holdOnly: true,
                                                     shellKeys: shell, wordKey: policy.acceptWordKey,
                                                     fullKey: policy.acceptFullKey))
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
                    self?.verifyInsert(text, field: preBefore?.field, preBefore: preBefore?.before)
                }
            }
        }
    }

    private func draw(_ ghost: GhostState, policy: AppPolicy) {
        var ghost = ghost
        // Nowhere when its request was read, but the line may have been found since (a bottom line
        // found on screen while the suggestion was on its way, Discord 2026-12-13): placed again
        // from the field's latest read, as `redrawPlaced` does for a ghost already up.
        if Self.isNowhere(ghost.geometry), let latest = latestContext, latest.context.field == ghost.field,
           latestBefore?.field == ghost.field, latestBefore?.before == latest.context.before {
            ghost.geometry = placedGeometry(latest.geometry, context: latest.context)
        }
        // A caret that is nowhere (off every display, or a Docs line not found yet): no ghost at
        // all, rather than a card in a screen corner.
        if Self.isNowhere(ghost.geometry) {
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
        let key = calibrationKey(for: ghost)
        let measured = key.flatMap { calibrations[$0] ?? calibrationStore.calibration(for: $0) }
        let mirror = mode == .mirror ? mirrorContent(field: ghost.field, geometry: ghost.geometry, measured: measured) : nil
        if mode == .mirror, mirror == nil { mode = .card }
        mirrorShown = mode == .mirror
        if DrawDebugLog.isEnabled {
            DrawDebugLog.note("ghost field=\(ghost.field.pid)/\(ghost.field.elementHash)/\(ghost.field.generation) app=\(ghost.app.bundleID) "
                + "key=\(key.map { "h\($0.caretHeight) s\($0.fontSize)" } ?? "nil") calibrated=\(measured != nil) "
                + "thisSession=\(key.map { calibrations[$0] != nil } ?? false)")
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
        if let key, calibrations[key] == nil || confirmingSize.contains(key), onLine, policy.screenContextAllowed {
            calibrate(ghost, key: key)
        }
    }

    /// An inline presentation of `text` at `geometry`'s caret, drawn the way a suggestion there would
    /// be (measured face and baseline, the app's tweaks and own look), for dictation's effect.
    func effectPresentation(_ text: String, context: TextContext, geometry: CaretGeometry) -> GhostPresentation {
        let policy = policy(bundleID: context.app.bundleID, urlHost: context.urlHost)
        let measured = calibrationKey(bundleID: context.app.bundleID, geometry: geometry).flatMap(calibration(for:))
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
    private func chooseMode(_ geometry: CaretGeometry, field: FieldID, caretAtLineEnd: Bool,
                            policy: AppPolicy) -> GhostMode {
        let state = latestEditState?.field == field ? latestEditState : nil
        return modeChooser.mode(for: geometry, caretAtLineEnd: caretAtLineEnd, preference: policy.overlay,
                                hasSelection: state?.hasSelection ?? true,
                                hasMarkedText: (state?.hasMarkedText ?? true) || composition.composing)
    }

    /// Mirror mode's line: the caret's line in the field's latest text, where it starts, and its
    /// background (the host's report, else the calibration strip's sample; else the presenter
    /// derives one). Nil when the latest text is another field's or the line start is unknown.
    private func mirrorContent(field: FieldID, geometry: CaretGeometry, measured: TextCalibration?) -> MirrorContent? {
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

    private func calibrationKey(for ghost: GhostState) -> CalibrationKey? {
        calibrationKey(bundleID: ghost.app.bundleID, geometry: ghost.geometry)
    }

    private func calibrationKey(bundleID: String, geometry: CaretGeometry) -> CalibrationKey? {
        guard geometry.quality >= .derived else { return nil }
        let size = geometry.font?.pointSize ?? 0
        return CalibrationKey(bundleID: bundleID, caretHeight: Int(geometry.caretRect.height.rounded()),
                              fontSize: Int((size * 2).rounded()), fontTag: FaceChoiceBook.fontTag(geometry.font))
    }

    /// This session's measurement for `key`, else the saved one.
    private func calibration(for key: CalibrationKey) -> TextCalibration? {
        calibrations[key] ?? calibrationStore.calibration(for: key)
    }

    /// Measures the host's painted text once per line style per session (bursts of 3 tries 2 s
    /// apart, a new burst 30 s after a failed one; `CalibrationRetry`), saves it, then redraws.
    private func calibrate(_ ghost: GhostState, key: CalibrationKey) {
        guard calibrating == nil else { DrawDebugLog.note("calibrate waiting: previous still running"); return }
        // Not enough typed text inside the field yet: wait without spending an attempt.
        guard TextCalibrationProbe.hasRoom(caretRect: ghost.geometry.caretRect, fieldFrame: ghost.geometry.fieldFrame)
        else { return }
        // The typed text on the caret's line: what the capture should show (match and verify).
        guard let before = latestBefore, before.field == ghost.field else { return }
        let lineText = String(before.before.split(separator: "\n", omittingEmptySubsequences: false).last ?? "")
        guard lineText.contains(where: { !$0.isWhitespace }) else { return }
        var retry = calibrationAttempts[key] ?? CalibrationRetry()
        guard retry.begin(at: .now) else { return }
        if calibrationAttempts.count > 256 { calibrationAttempts.removeAll() }
        calibrationAttempts[key] = retry
        let probe = calibrationProbe
        let caret = ghost.geometry.caretRect
        let fieldFrame = ghost.geometry.fieldFrame
        let pid = ghost.app.pid
        let font = ghost.geometry.font
        calibrating = Task { [weak self] in
            let measured = await probe.measure(pid: pid, caretRect: caret, fieldFrame: fieldFrame,
                                             lineText: lineText, font: font,
                                             ownPid: ProcessInfo.processInfo.processIdentifier)
            guard let self else { return }
            self.calibrating = nil
            guard let measured else { return }
            let previous = self.calibration(for: key)
            let result = measured.decided(previous: previous)
            self.noteFaceChange(app: ghost.app.bundleID, key: key, from: previous?.faceChoice ?? .none, to: result)
            if result.needsConfirmation { self.confirmingSize.insert(key) } else { self.confirmingSize.remove(key) }
            if self.calibrations.count > 256 { self.calibrations.removeAll() }
            self.calibrations[key] = result
            self.calibrationStore.save(result, for: key)
            if let visible = self.session.visibleGhost, self.calibrationKey(for: visible) == key {
                self.draw(visible, policy: self.policy(bundleID: visible.app.bundleID, urlHost: visible.urlHost))
            }
        }
    }

    /// Alignment check log: a face pick or size correction applied or cleared for a line style.
    private func noteFaceChange(app: String, key: CalibrationKey, from old: FaceChoice, to new: TextCalibration) {
        let choice = new.faceChoice
        let size = String(format: "%.1f", Double(key.fontSize) / 2)
        let host = new.hostXHeight.map { String(format: "%.2f", $0) } ?? "nil"
        let logKey = "change|\(app)|\(key.fontSize)"
        if old != choice {
            AlignmentCheckLog.note("correction app=\(app) size=\(size) face=\(old.family ?? "default")→\(choice.family ?? "default") "
                + String(format: "sizeFactor=%.3f→%.3f", old.sizeFactor, choice.sizeFactor) + " x(host)=\(host)", key: logKey)
        } else if new.needsConfirmation, let s = new.sizeSuggestion {
            AlignmentCheckLog.note("pending app=\(app) size=\(size) suggests sizeFactor=" + String(format: "%.3f", s)
                + " x(host)=\(host), measuring again to confirm", key: logKey)
        }
    }

    // MARK: Fields with no text positions

    /// True when the caret can be placed after the field's typed text: the reader only estimated
    /// it, and the caret ends the text, after a letter (not on an empty line), with nothing selected
    /// or composing.
    private static func canPlace(_ geometry: CaretGeometry, context: TextContext) -> Bool {
        geometry.quality == .estimated && geometry.fieldFrame != nil && context.after.isEmpty
            && context.selectionLength == 0 && !context.hasMarkedText
            && context.before.last.map { !$0.isNewline } ?? false
    }

    private static func anchorKey(_ app: AppIdentity, frame: CGRect) -> AnchorKey {
        AnchorKey(bundleID: app.bundleID, height: Int(frame.height.rounded()))
    }

    // MARK: Empty fields

    /// Where text starts in each app's fields (keyed by app and site), learned while typing a first
    /// line, for placing dictation's effect in an empty field that reports no caret position.
    private lazy var emptyFieldStarts: [String: EmptyFieldStart] = {
        guard let data = UserDefaults.standard.data(forKey: Self.emptyFieldStartsKey),
              let saved = try? JSONDecoder().decode([String: EmptyFieldStart].self, from: data) else { return [:] }
        return saved
    }()
    private static let emptyFieldStartsKey = "emptyFieldTextStarts"

    /// Per app or site and field shape: a composer's start isn't a search box's in the same app.
    private static func emptyFieldKey(_ context: TextContext, field: CGRect) -> String {
        context.app.bundleID + "|" + (context.urlHost ?? "") + "|" + EmptyFieldStart.sizeClass(of: field)
    }

    private func learnEmptyFieldStart(_ context: TextContext, geometry: CaretGeometry) {
        guard geometry.quality == .exact, let field = geometry.fieldFrame,
              !context.before.isEmpty, !context.before.contains(where: \.isNewline),
              context.selectionLength == 0, !context.hasMarkedText else { return }
        // The host's own position for the line's first character; else, with only a character or two
        // typed, their measured width (a font that differs from the host's is then off by a point at
        // most, where a longer line would be off by many).
        let width: CGFloat
        if let startX = geometry.lineStartX {
            width = geometry.caretRect.minX - startX
        } else if context.before.count <= 2, let size = geometry.font?.pointSize, size > 0 {
            let font = TextCalibrationProbe.font(for: geometry.font, size: size)
            let line = CTLineCreateWithAttributedString(
                NSAttributedString(string: context.before, attributes: [.init(kCTFontAttributeName as String): font]))
            width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        } else {
            return
        }
        guard var start = EmptyFieldStart.learn(caret: geometry.caretRect, field: field, lineWidth: width) else { return }
        start.fromHost = geometry.lineStartX != nil
        let key = Self.emptyFieldKey(context, field: field)
        let old = emptyFieldStarts[key]
        // A measured start never replaces one the host gave.
        if old?.fromHost == true, start.fromHost != true { return }
        // Only a move of a point or more is worth saving.
        if let old, abs(old.left - start.left) < 1, abs(old.top - start.top) < 1,
           abs(old.caretHeight - start.caretHeight) < 1 { return }
        // Full: make room by forgetting one (any), not every start learned so far.
        if emptyFieldStarts.count > 256, let drop = emptyFieldStarts.keys.first(where: { $0 != key }) {
            emptyFieldStarts[drop] = nil
        }
        emptyFieldStarts[key] = start
        Self.perf("empty field start learned: left=\(Int(start.left)) top=\(Int(start.top)) "
            + "from=\(geometry.lineStartX == nil ? "measure" : "host") app=\(context.app.bundleID)")
        if let data = try? JSONEncoder().encode(emptyFieldStarts) {
            UserDefaults.standard.set(data, forKey: Self.emptyFieldStartsKey)
        }
    }

    /// The caret for drawing dictation's effect: the suggestion geometry, or in an empty field that
    /// only has an estimate, where this app's text was seen to start.
    func effectGeometry(_ geometry: CaretGeometry, context: TextContext) -> CaretGeometry {
        let placed = placedGeometry(geometry, context: context)
        // Docs: the caret is only where its line was found on screen, never the hidden box.
        guard placed.quality < .derived, !Self.isDocsBox(geometry, context: context), let field = placed.fieldFrame,
              context.before.isEmpty, context.after.allSatisfy(\.isNewline),
              let start = emptyFieldStarts[Self.emptyFieldKey(context, field: field)], start.fits(in: field)
        else { return placed }
        var out = placed
        out.caretRect = start.caret(in: field)
        out.lineStartX = out.caretRect.minX
        out.quality = .derived
        return out
    }

    /// The reader's geometry, or, for a field with no text positions whose typed line was found on
    /// screen, a caret after that line ("derived", so Automatic draws inline).
    /// An estimate that could put the ghost over the field's typed text (`CaretMath.estimateCoversText`:
    /// no anchor yet, the anchor forgotten, or the caret past where the anchor can place it) gives
    /// "nowhere" instead: no ghost rather than a card over the typed words.
    private func placedGeometry(_ geometry: CaretGeometry, context: TextContext) -> CaretGeometry {
        if Self.isDocsBox(geometry, context: context) { return docsGeometry(geometry, context: context) }
        let placed = anchoredGeometry(geometry, context: context)
        guard placed.quality == .estimated, let frame = placed.fieldFrame,
              CaretMath.estimateCoversText(fieldFrame: frame, hasText: !context.before.isEmpty || !context.after.isEmpty)
        else { return placed }
        var nowhere = placed
        nowhere.caretRect = .zero
        nowhere.quality = .none
        return nowhere
    }

    /// The caret after the typed text from the field's last look (`TypedCaret`); before the first
    /// look, or once that look no longer places it, from where this app's one-line text starts
    /// (`TypedAnchorBook`). The reader's geometry when neither does.
    private func anchoredGeometry(_ geometry: CaretGeometry, context: TextContext) -> CaretGeometry {
        guard Self.canPlace(geometry, context: context), let frame = geometry.fieldFrame else { return geometry }
        var found: (caret: CGRect, size: CGFloat)?
        if let live = liveCaret, live.field == context.field {
            let size = live.caret.look.pointSize
            let font = TextCalibrationProbe.font(for: geometry.font, size: size)
            found = live.caret.caret(before: context.before, fieldFrame: frame, font: font).map { ($0, size) }
        }
        if found == nil, TypedTextAnchor.isPlaceable(before: context.before),
           let anchor = typedAnchors.anchor(for: Self.anchorKey(context.app, frame: frame)) {
            let font = TextCalibrationProbe.font(for: geometry.font, size: anchor.pointSize)
            found = anchor.caret(after: context.before, fieldFrame: frame, font: font).map { ($0, anchor.pointSize) }
        }
        guard let found else { return geometry }
        var placed = geometry
        placed.caretRect = found.caret
        placed.quality = .derived
        var hint = geometry.font ?? FontHint()
        hint.pointSize = found.size
        placed.font = hint
        return placed
    }

    /// A look (`locateTypedTextIfNeeded`) at the field's latest read `delay` from now, if focus is
    /// still there (one waiting at a time). Looks otherwise start only on a read, so a pause in
    /// typing right after the text wrapped left the field without a ghost.
    private func scheduleLook(field: FieldID, after delay: Duration) {
        guard !lookPending else { return }
        lookPending = true
        Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self else { return }
            self.lookPending = false
            // The field's latest read, whatever typing has added since this was asked for.
            guard let latest = self.latestContext, latest.context.field == field else { return }
            let policy = self.policy(bundleID: latest.context.app.bundleID, urlHost: latest.context.urlHost)
            self.locateTypedTextIfNeeded(latest.context, geometry: latest.geometry, policy: policy)
        }
    }

    /// Looks for the caret on screen when the reader could only estimate it (`TypedTextLocator`):
    /// right away (`minimumLookGap` apart) while nothing places it, else at most every
    /// `relocateInterval` while typing, each once the text has sat still `lookSettle`.
    private func locateTypedTextIfNeeded(_ context: TextContext, geometry: CaretGeometry, policy: AppPolicy) {
        if Self.isDocsBox(geometry, context: context) {
            locateDocsLineIfNeeded(context, geometry: geometry, policy: policy)
            return
        }
        guard policy.screenContextAllowed, Self.canPlace(geometry, context: context),
              TypedTextAnchor.isEligible(before: context.before), let frame = geometry.fieldFrame else { return }
        let now = ContinuousClock.now
        if typedAt?.field != context.field || typedAt?.text != context.before {
            typedAt = (context.field, context.before, now)
        }
        let live = liveCaret?.field == context.field ? liveCaret?.caret : nil
        let placed = anchoredGeometry(geometry, context: context).quality == .derived
        // Already seen at exactly this text: nothing to look for.
        if placed, live?.text == context.before, live?.fieldHeight == frame.height { return }
        let since = lastLocate.flatMap { $0.field == context.field ? now - $0.at : nil }
        var delay: Duration = .zero
        let missed = lookMisses?.field == context.field && (lookMisses?.count ?? 0) >= 2
        if !placed || live == nil, !missed {
            if let since, since < Self.minimumLookGap { delay = Self.minimumLookGap - since }
        } else if let since, since < Self.relocateInterval {
            delay = Self.relocateInterval - since
        }
        if let at = typedAt?.at, now - at < Self.lookSettle { delay = max(delay, Self.lookSettle - (now - at)) }
        guard delay == .zero, locating == nil else {
            scheduleLook(field: context.field, after: max(delay, Self.lookSettle))
            return
        }
        lastLocate = (context.field, now)
        let locator = textLocator
        let field = context.field
        let text = context.before
        let font = geometry.font
        let height = frame.height
        let key = Self.anchorKey(context.app, frame: frame)
        let known = typedAnchors.anchor(for: key)
            ?? typedAnchors.all.first(where: { $0.key.bundleID == context.app.bundleID })?.value
        locating = Task { [weak self] in
            let look = await locator.locate(pid: field.pid, fieldFrame: frame, before: text, font: font, known: known,
                                            ownPid: ProcessInfo.processInfo.processIdentifier)
            guard let self else { return }
            self.locating = nil
            // A look of text typing has since added to still holds: the caret moves on by what was
            // added (`TypedCaret`). Anything else changed it: the look says nothing now.
            guard let latest = self.latestBefore, latest.field == field, latest.before.hasPrefix(text) else { return }
            if let look {
                self.liveCaret = (field, TypedCaret(look: look, text: text, fieldHeight: height))
                self.lookMisses = nil
                if let start = look.lineStart, self.typedAnchors.noteFound(start, for: key) {
                    self.anchorStore.set(self.typedAnchors.anchor(for: key), for: key)
                }
            } else {
                // Only a miss of a field's whole one-line text says its saved line start is wrong.
                if InkCaret.tails(before: text).first?.isWholeText == true, self.typedAnchors.noteMissed(for: key) {
                    self.anchorStore.set(nil, for: key)
                }
                let count = (self.lookMisses?.field == field ? self.lookMisses?.count ?? 0 : 0) + 1
                self.lookMisses = (field, count)
                if count >= 3, self.liveCaret?.field == field { self.liveCaret = nil }
                // Once more shortly, while the text stays the same: the host may not have painted it yet.
                if latest.before == text, self.lookRetry?.field != field || self.lookRetry?.text != text {
                    self.lookRetry = (field, text)
                    self.scheduleLook(field: field, after: Self.lookRetryDelay)
                }
            }
            self.redrawPlaced(field: field)
        }
    }

    /// A caret on no display, or a Docs line not found yet (`docsGeometry`): nothing to draw at.
    private static func isNowhere(_ geometry: CaretGeometry) -> Bool {
        geometry.quality == .none && geometry.caretRect == .zero
    }

    // MARK: Google Docs

    /// True for Google Docs' hidden input box (`DocsCanvas`).
    private static func isDocsBox(_ geometry: CaretGeometry, context: TextContext) -> Bool {
        DocsCanvas.isHiddenInputBox(urlHost: context.urlHost, fieldFrame: geometry.fieldFrame,
                                    displays: NSScreen.screens.map(\.frame))
    }

    /// The face Docs text is drawn and measured in: the reported one, else Docs' default (Arial).
    private static func docsFace(_ geometry: CaretGeometry, size: CGFloat, fitted: FontHint? = nil) -> FontHint {
        var face = geometry.font ?? FontHint()
        if face.name == nil && face.family == nil {
            // Chrome names no face: the one the line fitted in on screen, else Docs' default.
            face.name = fitted?.name ?? "ArialMT"
            face.family = fitted?.family ?? "Arial"
        }
        face.pointSize = size
        face.sizeFactor = 1
        return face
    }

    /// Docs carets inside a paragraph (crunch job 69): found on screen from the text on both sides
    /// of the caret. On by default (the user, 2026-12-02); off with `defaults write <bundle id>
    /// HunchDocsMidParagraph -bool NO` or `HUNCH_DOCS_MID_PARAGRAPH=0`.
    static let docsMidParagraph: Bool = {
        if let env = ProcessInfo.processInfo.environment["HUNCH_DOCS_MID_PARAGRAPH"] { return env == "1" }
        return UserDefaults.standard.object(forKey: "HunchDocsMidParagraph") as? Bool ?? true
    }()

    /// The caret after the paragraph's text on the line found on screen; "nowhere" (no ghost)
    /// until that line is found, mid-paragraph (unless `docsMidParagraph`), or once the anchor no
    /// longer holds.
    private func docsGeometry(_ geometry: CaretGeometry, context: TextContext) -> CaretGeometry {
        var nowhere = geometry
        nowhere.caretRect = .zero
        nowhere.quality = .none
        let atParagraphEnd = context.after.replacingOccurrences(of: "\u{200B}", with: "")
            .first.map(\.isNewline) ?? true
        guard atParagraphEnd || Self.docsMidParagraph, context.selectionLength == 0, !context.hasMarkedText,
              let held = docsAnchor, held.field == context.field else { return nowhere }
        let face = Self.docsFace(geometry, size: held.anchor.pointSize, fitted: held.anchor.face)
        let font = TextCalibrationProbe.font(for: face, size: held.anchor.pointSize)
        guard let caret = held.anchor.caret(paragraph: DocsCanvas.paragraphBefore(context.before), font: font)
        else { return nowhere }
        var placed = geometry
        placed.caretRect = caret
        placed.quality = .derived
        placed.font = face
        placed.lineStartX = nil
        // The hidden box isn't the text column (it starts at the editor's left in Chrome): room
        // checks stop at the column found on screen instead.
        placed.fieldFrame = held.anchor.columnFrame
        return placed
    }

    /// Looks for the caret's line on the Docs page when there is no anchor for this field, the
    /// anchor stopped holding, or a while has passed (the page may have scrolled).
    private func locateDocsLineIfNeeded(_ context: TextContext, geometry: CaretGeometry, policy: AppPolicy) {
        // The capture only places the caret (a few numbers are kept, never its text), and Docs has
        // no other way to show where the caret is.
        // Screen context off: the window isn't captured (job 121; suggestions are off there too).
        guard locating == nil, settings().screenContextEnabled, policy.screenContextAllowed,
              !DocsCanvas.isBrailleOff(before: context.before, after: context.after) else { return }
        let paragraph = DocsCanvas.paragraphBefore(context.before)
        guard paragraph.filter({ !$0.isWhitespace }).count >= DocsCanvas.minimumLineCharacters else { return }
        let holds = docsGeometry(geometry, context: context).quality == .derived
        let since = lastLocate.flatMap { $0.field == context.field ? ContinuousClock.now - $0.at : nil }
        // A line whose alignment isn't known yet is looked at again sooner: a centered one (Slides
        // titles) drifts by half of what is typed until a second look shows it.
        let settled = holds && (docsAnchor?.anchor.alignmentKnown ?? false)
        if let since, since < (settled ? Self.docsRefreshInterval : Self.relocateInterval) { return }
        guard let window = Self.frontWindowFrame(pid: context.field.pid) else { return }
        lastLocate = (context.field, .now)
        let locator = docsLocator
        let field = context.field
        let font = geometry.font
        let preferredFace = docsFittedFace
        let near = docsAnchor.flatMap { $0.field == context.field ? $0.anchor.screenLine : nil }
        let after = Self.docsMidParagraph ? DocsCanvas.paragraphAfter(context.after) : ""
        let scrolls = docsScrolls
        let document = context.before + context.after
        locating = Task { [weak self] in
            let anchor = await locator.locate(pid: field.pid, windowFrame: window, paragraph: paragraph, after: after,
                                              document: document, font: font, preferredFace: preferredFace, near: near,
                                              ownPid: ProcessInfo.processInfo.processIdentifier)
            guard let self else { return }
            self.locating = nil
            guard self.latestBefore?.field == field else { return }
            // The page scrolled while looking: the capture may show it mid-way. The look after the
            // scroll settles counts instead.
            guard self.docsScrolls == scrolls else { return }
            Self.perf("docs locate: \(anchor == nil ? "not found" : "found") size=\(anchor.map { String(format: "%.1f", $0.pointSize) } ?? "-")")
            if var anchor {
                if let previous = self.docsAnchor, previous.field == field {
                    anchor = Self.withAlignment(anchor, previous: previous.anchor)
                }
                self.docsAnchor = (field, anchor)
                self.docsFittedFace = anchor.face
            } else if self.docsAnchor?.field == field {
                // The line wasn't found again: what was found before may be stale.
                self.docsAnchor = nil
            }
            self.redrawPlaced(field: field)
        }
    }

    /// `anchor` with the alignment two looks at the same line show, else the one known before.
    private static func withAlignment(_ anchor: DocsLineAnchor, previous: DocsLineAnchor) -> DocsLineAnchor {
        var anchor = anchor
        if let seen = DocsCaretLocator.alignment(previous: previous, current: anchor) {
            anchor.alignment = seen
            anchor.alignmentKnown = true
            if seen != .left { perf("docs locate: line aligned \(seen.rawValue)") }
        } else if abs(previous.baseline - anchor.baseline) < 2 {  // same line: keep what was known
            anchor.alignment = previous.alignment
            anchor.alignmentKnown = previous.alignmentKnown
        }
        return anchor
    }

    // MARK: New-app chip

    /// The new-app chip (`NewAppChipController`); its hooks are set by the app delegate.
    let newAppChip = NewAppChipController()

    /// A suggestion or fix showed up in the field the user is in: the chip, if its place has one pending.
    private func showNewAppChipIfNeeded() {
        guard let (context, raw) = latestContext, !docsBrailleHint.isShowing else { return }
        newAppChip.trigger(context, geometry: raw, policy: policy(bundleID: context.app.bundleID, urlHost: context.urlHost))
    }

    /// A fix went in (+1) or was taken back (−1) in `field`.
    private func noteFixMoment(_ delta: Int, field: FieldID) {
        guard let context = latestContext?.context, context.field == field else { return }
        newAppChip.noteFix(delta, bundleID: context.app.bundleID, urlHost: context.urlHost)
        if delta > 0 { showNewAppChipIfNeeded() }
    }

    // MARK: Style keys hint

    private let styleKeysHint = StyleKeysHintPanel()

    /// The one-time style keys hint (`StyleKeysHint`) on the suggestion just shown, in an app where the
    /// new-app chip was closed with suggestions left on. It stays until Got It (the hint is then done) or focus
    /// leaves the fields Hunch serves (it comes back on a later suggestion).
    private func showStyleKeysHintIfNeeded() {
        guard !styleKeysHint.isShowing, let ghost = session.visibleGhost else { return }
        let defaults = UserDefaults.standard
        let eligible = (defaults.stringArray(forKey: StyleKeysHint.eligibleAppsKey) ?? []).contains(ghost.app.bundleID)
        let settings = settings()
        guard StyleKeysHint.shouldShow(shown: defaults.bool(forKey: StyleKeysHint.shownKey), eligibleApp: eligible,
                                       stylesUsable: !SuggestionStyleRing.usable(settings.suggestionStyles).isEmpty,
                                       otherCardShowing: newAppChip.isShowing || docsBrailleHint.isShowing)
        else { return }
        let caret = ghost.geometry.caretRect
        let body = StyleKeysHint.body(next: settings.bindings.styleNext?.displayName,
                                      previous: settings.bindings.stylePrevious?.displayName)
        // Done once answered (Got It); hidden by a focus change before that, it shows again on a later suggestion.
        styleKeysHint.show(topLeft: CGPoint(x: caret.minX, y: caret.minY - 8), body: body,
                           icon: settings.menuBarIcon, onDismiss: { defaults.set(true, forKey: StyleKeysHint.shownKey) })
        Self.perf("style-keys hint shown")
    }

    // MARK: Docs braille hint

    private let docsBrailleHint = DocsBrailleHintPanel()

    /// The one-time hint (`DocsBrailleHint`, off by default) while the focused Docs box holds only
    /// Docs' placeholder; hidden again once text shows up or focus leaves Docs.
    private func showDocsBrailleHintIfNeeded(_ context: TextContext, geometry: CaretGeometry, suggestionsOn: Bool) {
        let isDocs = Self.isDocsBox(geometry, context: context)
            && DocsBrailleHint.isDocsDocument(windowTitle: context.windowTitle)
        let off = suggestionsOn && isDocs && DocsCanvas.isBrailleOff(before: context.before, after: context.after)
        guard off else {
            if docsBrailleHint.isShowing { docsBrailleHint.hide() }
            return
        }
        guard DocsBrailleHint.shouldShow(enabled: DocsBrailleHint.enabled,
                                         dismissed: UserDefaults.standard.bool(forKey: DocsBrailleHint.dismissedKey),
                                         brailleOff: off, alreadyShowing: docsBrailleHint.isShowing),
              let window = Self.frontWindowFrame(pid: context.field.pid) else { return }
        // Chrome's box sits at the editor's top-left; Safari's is off screen, so the window's.
        let box = geometry.fieldFrame.flatMap { frame in
            NSScreen.screens.contains { $0.frame.intersects(frame) } ? frame : nil
        }
        let topLeft = box.map { CGPoint(x: $0.minX + 24, y: $0.maxY - 24) }
            ?? CGPoint(x: window.minX + 120, y: window.maxY - 160)
        let markDismissed = { UserDefaults.standard.set(true, forKey: DocsBrailleHint.dismissedKey) }
        newAppChip.hide()
        docsBrailleHint.show(topLeft: topLeft, icon: settings().menuBarIcon, onOpen: { [weak self] in
            markDismissed()
            self?.openDocsAccessibilitySettings(docsPID: context.field.pid)
        }, onDismiss: markDismissed)
        Self.perf("docs braille hint shown")
    }

    /// Opens Docs' Accessibility settings dialog through its menu search (Option-/, "accessibility",
    /// Return), so the user ticks the boxes there; nothing is toggled blind. Each key goes only while Docs'
    /// box still has focus in the front app and nothing holds secure input (`DocsBrailleHint.maySend`);
    /// a focus change cancels the rest (`hideFloatingCards`).
    private func openDocsAccessibilitySettings(docsPID: pid_t) {
        let poster = CGKeyEventPoster()
        brailleOpen?.cancel()
        brailleOpen = Task { @MainActor [weak self] in
            @MainActor func mayPost() -> Bool {
                guard let self, !Task.isCancelled else { return false }
                let stillDocs = self.latestContext.map {
                    $0.context.field.pid == docsPID && Self.isDocsBox($0.geometry, context: $0.context)
                } ?? false
                return DocsBrailleHint.maySend(frontPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                                               docsPID: docsPID, stillDocsBox: stillDocs,
                                               secureInput: IsSecureEventInputEnabled())
            }
            guard mayPost() else { return }
            _ = poster.postKey(keyCode: UInt16(kVK_ANSI_Slash), flags: .maskAlternate)
            try? await Task.sleep(for: .milliseconds(300))
            guard mayPost() else { return }
            for unit in DocsBrailleHint.menuSearchText.utf16 { _ = poster.postUnicode([unit]) }
            try? await Task.sleep(for: .milliseconds(500))
            guard mayPost() else { return }
            _ = poster.postKey(keyCode: UInt16(kVK_Return))
        }
    }
    private var brailleOpen: Task<Void, Never>?

    /// Focus left every field Hunch serves (blocked, secure, or gone): the floating cards that point at a
    /// field go too, the braille card's key steps stop, and the Docs scroll watch ends.
    private func hideFloatingCards() {
        brailleOpen?.cancel()
        brailleOpen = nil
        if docsBrailleHint.isShowing { docsBrailleHint.hide() }
        if styleKeysHint.isShowing { styleKeysHint.hide() }
        watchDocsScroll(false)
    }

    // MARK: Docs scrolling

    /// Scroll-wheel events while a Docs field has focus: the page moves under a held anchor, so the
    /// ghost hides at once and the line is looked for again once scrolling stops.
    private var docsScrollMonitor: Any?
    private var docsScrollSettle: Task<Void, Never>?
    /// Counts scroll bursts, so a look that started before one is ignored.
    private var docsScrolls = 0
    /// Quiet time after the last scroll event before looking again.
    static let docsScrollSettleTime: Duration = .milliseconds(350)

    /// Watches the scroll wheel while the focused field is Docs' hidden box, and only then.
    private func watchDocsScroll(_ on: Bool) {
        if on, docsScrollMonitor == nil {
            docsScrollMonitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] _ in
                MainActor.assumeIsolated { self?.docsScrolled() }
            }
        } else if !on, let monitor = docsScrollMonitor {
            NSEvent.removeMonitor(monitor)
            docsScrollMonitor = nil
            docsScrollSettle?.cancel()
            docsScrollSettle = nil
        }
    }

    private func docsScrolled() {
        guard let (context, _) = latestContext else { return }
        let field = context.field
        // The first event of a burst: only scrolling over the host's window moves the page.
        if docsScrollSettle == nil {
            guard let window = Self.frontWindowFrame(pid: field.pid), window.contains(NSEvent.mouseLocation) else { return }
        }
        docsScrolls += 1
        if docsAnchor?.field == field {
            docsAnchor = nil
            redrawPlaced(field: field)
        }
        docsScrollSettle?.cancel()
        docsScrollSettle = Task { [weak self] in
            try? await Task.sleep(for: Self.docsScrollSettleTime)
            guard !Task.isCancelled, let self else { return }
            // A look still running from before the scroll is ignored when it ends; wait for it.
            for _ in 0..<40 where self.locating != nil {
                try? await Task.sleep(for: .milliseconds(100))
                if Task.isCancelled { return }
            }
            self.docsScrollSettle = nil
            guard let (latest, raw) = self.latestContext, latest.field == field,
                  Self.isDocsBox(raw, context: latest) else { return }
            self.lastLocate = nil
            self.locateDocsLineIfNeeded(latest, geometry: raw,
                                        policy: self.policy(bundleID: latest.app.bundleID, urlHost: latest.urlHost))
        }
    }

    /// The frontmost on-screen window of `pid`, AppKit global coordinates.
    static func frontWindowFrame(pid: pid_t) -> CGRect? {
        guard let infos = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { return nil }
        let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
        for info in infos {   // front to back
            guard (info[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  (info[kCGWindowLayer as String] as? Int) == 0,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let cg = CGRect(dictionaryRepresentation: dict as CFDictionary), cg.width > 100, cg.height > 100
            else { continue }
            return CGRect(x: cg.minX, y: primaryHeight - cg.maxY, width: cg.width, height: cg.height)
        }
        return nil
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

    private func publish(_ ghost: GhostState, policy: AppPolicy) {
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

    private func policy(bundleID: String, urlHost: String?) -> AppPolicy {
        policies.resolve(bundleID: bundleID, urlHost: urlHost).policy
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

    private func startRequest(id: RequestID, context: TextContext) {
        Self.perf("request id=\(id.raw)")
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
        let continuesWord = context.before.last.map { $0.isLetter || $0.isNumber } ?? false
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
                var text: String? = if case .show(let text) = result.outcome { text } else { nil }
                if let raw = text, !shorthand.isEmpty {
                    let swapped = ShorthandSwap.apply(raw, profile: shorthand, continuesWord: continuesWord)
                    text = swapped.text
                    if !swapped.swaps.isEmpty {
                        Self.perf("shorthand id=\(id.raw) swaps=\(swapped.swaps.count) cap=\(shorthand.cap) "
                                  + "qualifying=\(shorthand.forms.count)")
                    }
                }
                let late = id != self.session.latestRequestID
                self.send(.result(id: result.id, text: text, requestContext: context))
                if case .suppress(.lowConfidence) = result.outcome, !late {
                    self.showHeldBackHint(for: context, shortfall: result.heldBack?.shortfall)
                }
                // A late result shows only the part not typed yet, so compare the ghost's end.
                let displayed = text.map { text in
                    self.session.visibleGhost.map { !$0.remaining.isEmpty && text.hasSuffix($0.remaining) } ?? false
                } ?? false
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
                    self.showStyleKeysHintIfNeeded()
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

    private func makeRequest(id: RequestID, context: TextContext, policy: AppPolicy) -> CompletionRequest {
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
        var request = SuggestionRequestBuilder.make(id: id, context: context, policy: policy, settings: settings(),
                                                    environment: environment)
        request.input.toneDiagnostic = toneDiagnostic(tone, context: context, policy: policy,
                                                      style: environment.style?.name)
        shorthandTone = (context.field, tone.reading.tone, environment.style?.id)
        if let line = ShorthandGate.consoleLine(shorthandOutcome(policy: policy, field: context.field)),
           let diagnostic = request.input.toneDiagnostic {
            request.input.toneDiagnostic = diagnostic + "\n" + line
        }
        evalCapture.noteRequest(context, screen: request.input.screenContext)
        // Screen timing (perf.log only): how old the screen this request carries is, "none" when it
        // carries none though screen context is allowed here, "off" when it isn't.
        let screenNote: String
        if !policy.screenContextAllowed || screen == nil { screenNote = "off" }
        else if request.input.screenContext == nil { screenNote = "none" }
        else if let age = screen?.excerptAge(for: context.field, policy: policy) {
            screenNote = String(Int(Double(age.components.seconds) * 1000 + Double(age.components.attoseconds) / 1e15))
        } else { screenNote = "none" }
        Self.perf("request-screen id=\(id.raw) app=\(context.urlHost ?? context.app.bundleID) "
                  + "chars=\(context.before.count) screenAgeMs=\(screenNote)"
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

    // MARK: Write for me

    /// Asks the focus tracker for a read now (the next context arrives through `handle`).
    func requestContextNow() { requestFreshContext() }

    /// The newest suggestion request id: a write on the shared model runs as this id, so it is the
    /// newest job there until the user types again.
    var currentRequestID: RequestID { session.newestRequestID }

    /// The writer, the place and the reference text for a write-for-me draft, built like a
    /// suggestion's prompt input. `before`/`after` are the field's text around the range.
    func writeInput(context: TextContext, textBefore: String, textAfter: String) async -> PromptInput {
        let policy = policy(bundleID: context.app.bundleID, urlHost: context.urlHost)
        let settings = settings()
        let instructions = settings.customInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        let excerpt = screen?.excerptText(for: context.field, policy: policy)
        let tone = threadToneReading(for: context, screen: excerpt)
        var input = PromptInput(
            before: textBefore, after: textAfter,
            surface: policy.omitSurfaceContext ? .unknown : context.metadata.surface,
            globalInstructions: instructions.isEmpty ? nil : instructions,
            appInstructions: SuggestionRequestBuilder.placeInstructions(
                policy: policy, threadTone: tone.reading.tone, styled: false),
            aboutWriter: settings.usePersonalInfo && policy.personalInfoAllowed
                ? Self.aboutWriter(aboutMe: settings.aboutMe) : nil,
            preferredLanguages: InputMethodState.shared.promptLanguages,
            maxWords: 0, allowNewlines: true,
            screenContext: excerpt,
            clipboard: clipboard?.excerpt(for: context, policy: policy),
            appName: context.app.localizedName,
            domain: context.urlHost,
            windowTitle: settings.windowTitleContextEnabled ? context.windowTitle : nil,
            allowedScripts: InputSourceScripts.shared.allowed,
            preferredHanScript: InputSourceScripts.shared.preferredHan,
            fieldLabel: context.metadata.label ?? context.metadata.placeholder,
            quoteStyle: policy.smartQuotesEnabled ? .matchField : .straight)
        // For telling my messages from theirs in name-labeled chats (never put into the prompt by itself).
        input.writerName = NSFullUserName()
        input.toneDiagnostic = toneDiagnostic(tone, context: context, policy: policy, style: nil)
        if let learning {
            let appKey = AppKey.make(bundleID: context.app.bundleID, urlHost: context.urlHost)
            let allowed = CodeSurfaceRules.learningAllowed(policy: policy, surface: context.metadata.surface)
            input.styleExamples = await learning.styleExamples(for: textBefore, field: context.field, appKey: appKey,
                                                               learningAllowed: allowed)
        }
        return input
    }

    /// Dictation's view of the field it starts in: the app's settings, and the screen text near it
    /// (nil unless screen awareness is on and allowed there).
    /// What dictation may do in the app in front: from the field's policy, or with no readable field,
    /// from why focus was blocked and the frontmost app's policy.
    /// The focus engine's latest word on the app in front, for the clipboard's source check.
    func clipboardFocus(frontmost: String?) -> ClipboardSource.Focus? {
        if let context = latestContext?.context {
            // A read with suggestions off (autocorrect only) is not a read for the clipboard's sake.
            if !settings().enabled { return ClipboardSource.Focus(bundleID: context.app.bundleID, blockReason: .globallyDisabled) }
            return ClipboardSource.Focus(bundleID: context.app.bundleID, urlHost: context.urlHost)
        }
        // Secure Input can block before the app is known: it's the one in front.
        guard let block = latestBlock, let bundleID = block.app?.bundleID ?? frontmost else { return nil }
        return ClipboardSource.Focus(bundleID: bundleID, blockReason: block.reason)
    }

    /// Focus is on something dictation can type into: a read field, or one blocked for another
    /// reason than not being editable (an app Hunch is off in, a selection, marked text…).
    var focusIsOnTextField: Bool {
        if latestContext != nil { return true }
        guard let block = latestBlock else { return false }
        return block.reason != .notEditable
    }

    func dictationPrivacy(frontmostBundleID: String?) -> DictationPrivacy {
        if let context = latestContext?.context {
            return DictationPrivacy.decide(policy: policy(bundleID: context.app.bundleID, urlHost: context.urlHost),
                                           blockReason: settings().enabled ? nil : .globallyDisabled)
        }
        let bundleID = latestBlock?.app?.bundleID ?? frontmostBundleID
        let appPolicy = bundleID.map { policy(bundleID: $0, urlHost: nil) } ?? .default
        return DictationPrivacy.decide(policy: appPolicy, blockReason: latestBlock?.reason)
    }

    /// The app's settings for dictation that started with no readable field (by bundle ID only).
    func dictationPolicy(bundleID: String) -> AppPolicy {
        policy(bundleID: bundleID, urlHost: nil)
    }

    func dictationReference(context: TextContext) -> (policy: AppPolicy, screen: String?) {
        let policy = policy(bundleID: context.app.bundleID, urlHost: context.urlHost)
        return (policy, screen?.excerptText(for: context.field, policy: policy))
    }

    /// For dictation in a chat: the conversation's tone (as suggestions read it) and the style picked
    /// for the field, which decide whether dictation writes the user's chat style and shorthand.
    /// `screen`: the excerpt `dictationReference` gave.
    func dictationTone(context: TextContext, screen: String?) -> (tone: ThreadTone?, styleID: String?) {
        (threadToneReading(for: context, screen: screen).reading.tone, style(for: context)?.id)
    }

    /// Whether "Use my chat shorthand" is on and learning is allowed in this place.
    func dictationUsesShorthand(policy: AppPolicy, context: TextContext) -> Bool {
        settings().suggestionsUseChatShorthand && settings().learning.enabled
            && CodeSurfaceRules.learningAllowed(policy: policy, surface: context.metadata.surface)
    }

    /// A shell prompt's request: the screen lines and the prompt line as the text, one line out,
    /// none of the writer's prose settings (instructions, About me, screen OCR, clipboard).
    private func makeShellRequest(id: RequestID, context: TextContext) -> CompletionRequest {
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
