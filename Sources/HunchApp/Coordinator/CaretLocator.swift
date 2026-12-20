import AppKit
import CoreText
import Foundation
import HunchCore
import HunchFocus
import HunchPolicy
import HunchScreen
import HunchText

/// Finds where the caret is in fields that report no text positions, for the coordinator: the typed
/// line found on screen (`TypedTextLocator`), Google Docs' line (`DocsCaretLocator`, re-looked for
/// after the page scrolls), and where text starts in an empty field (`EmptyFieldStartBook`).
/// `CaretPlacement` decides from what this has seen; this owns the looks and what they found.
@MainActor
final class CaretLocator {
    struct Hooks {
        /// The focused field's last read and its geometry as the reader gave it.
        var latestContext: () -> (context: TextContext, geometry: CaretGeometry)? = { nil }
        /// The text before the caret in the field last read.
        var latestBefore: () -> (field: FieldID, before: String)? = { nil }
        var policy: (_ bundleID: String, _ urlHost: String?) -> AppPolicy = { _, _ in AppPolicy() }
        /// Screen context in effect for the app (every capture here checks it).
        var screenOn: (AppPolicy) -> Bool = { _ in false }
        /// A look would capture the screen: the Screen card may offer to turn screen context on.
        var screenCard: (TextContext, CaretGeometry, AppPolicy, _ estimatedCaret: Bool) -> Void = { _, _, _, _ in }
        /// What was found for `field` changed: redraw its ghost.
        var redraw: (FieldID) -> Void = { _ in }
    }

    var hooks = Hooks()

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
    /// The last look's caret per field (`TypedCaret`), which places it until typing moves it past
    /// what the look can say (the field rewraps, the caret runs past the line's end). In memory only.
    private var liveCaret: (field: FieldID, caret: TypedCaret)?
    /// Looks in a row that found nothing, and for which field: `liveCaret` is dropped at three, and
    /// after a miss the next look waits `LookSchedule.relocateInterval` (a field whose text never shows on
    /// screen isn't captured on every keystroke).
    private var lookMisses: (field: FieldID, count: Int)?
    /// When the field's text last changed: a look waits for it to sit still (`LookSchedule.settle`).
    private var typedAt: (field: FieldID, text: String, at: ContinuousClock.Instant)?
    /// The text a missed look was last retried for (once per text, `LookSchedule.retryDelay`).
    private var lookRetry: (field: FieldID, text: String)?
    private var lookPending = false
    /// Google Docs (`DocsCanvas`): where the caret's line was found on screen, per field.
    private let docsLocator = DocsCaretLocator()
    private var docsAnchor: (field: FieldID, anchor: DocsLineAnchor)?
    /// The face the last Docs line fitted in (Chrome names none), tried first next time.
    private var docsFittedFace: FontHint?

    init(anchorStore: TypedAnchorStore) {
        self.anchorStore = anchorStore
        self.typedAnchors = TypedAnchorBook(anchors: anchorStore.anchors)
    }

    /// What places the caret in `context`'s field (`CaretPlacement`): the field's own look and Docs
    /// line, this app's saved line start for a field of this height.
    private func placement(_ geometry: CaretGeometry, context: TextContext) -> CaretPlacement {
        let frame = geometry.fieldFrame
        return CaretPlacement(
            live: liveCaret?.field == context.field ? liveCaret?.caret : nil,
            anchor: frame.flatMap { typedAnchors.anchor(for: Self.anchorKey(context.app, frame: $0)) },
            docsAnchor: docsAnchor?.field == context.field ? docsAnchor?.anchor : nil,
            isDocsBox: Self.isDocsBox(geometry, context: context),
            docsMidParagraph: Self.docsMidParagraph,
            estimateCoversText: frame.map {
                CaretMath.estimateCoversText(fieldFrame: $0, hasText: !context.before.isEmpty || !context.after.isEmpty)
            } ?? false,
            font: { TextCalibrationProbe.font(for: $0, size: $1) })
    }

    private static func anchorKey(_ app: AppIdentity, frame: CGRect) -> AnchorKey {
        AnchorKey(bundleID: app.bundleID, height: Int(frame.height.rounded()))
    }

    // MARK: Empty fields

    /// Where text starts in each app's fields (keyed by app and site), learned while typing a first
    /// line, for placing dictation's effect in an empty field that reports no caret position.
    private lazy var emptyFieldStarts: EmptyFieldStartBook = {
        guard let data = UserDefaults.standard.data(forKey: Self.emptyFieldStartsKey),
              let saved = try? JSONDecoder().decode([String: EmptyFieldStart].self, from: data)
        else { return EmptyFieldStartBook() }
        return EmptyFieldStartBook(saved)
    }()
    private static let emptyFieldStartsKey = "emptyFieldTextStarts"

    /// Per app or site and field shape: a composer's start isn't a search box's in the same app.
    private static func emptyFieldKey(_ context: TextContext, field: CGRect) -> String {
        EmptyFieldStartBook.key(bundleID: context.app.bundleID, urlHost: context.urlHost, field: field)
    }

    func learnEmptyFieldStart(_ context: TextContext, geometry: CaretGeometry) {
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
        // A measured start never replaces one the host gave; a move under a point isn't kept.
        guard emptyFieldStarts.note(start, for: Self.emptyFieldKey(context, field: field)) else { return }
        SuggestionCoordinator.perf("empty field start learned: left=\(Int(start.left)) top=\(Int(start.top)) "
            + "from=\(geometry.lineStartX == nil ? "measure" : "host") app=\(context.app.bundleID)")
        if let data = try? JSONEncoder().encode(emptyFieldStarts.starts) {
            UserDefaults.standard.set(data, forKey: Self.emptyFieldStartsKey)
        }
    }

    /// The caret for drawing dictation's effect: the suggestion geometry, or in an empty field that
    /// only has an estimate, where this app's text was seen to start.
    func effectGeometry(_ geometry: CaretGeometry, context: TextContext) -> CaretGeometry {
        placement(geometry, context: context).effect(geometry, context: context) { [emptyFieldStarts] field in
            emptyFieldStarts[Self.emptyFieldKey(context, field: field)]
        }
    }

    /// The reader's geometry, or the caret `CaretPlacement` finds (after the typed line found on
    /// screen, after Docs' line); "nowhere" where an estimate could land over typed text.
    func placedGeometry(_ geometry: CaretGeometry, context: TextContext) -> CaretGeometry {
        placement(geometry, context: context).placed(geometry, context: context)
    }

    /// The caret after the typed text from the field's last look, else this app's saved line start.
    private func anchoredGeometry(_ geometry: CaretGeometry, context: TextContext) -> CaretGeometry {
        placement(geometry, context: context).anchored(geometry, context: context)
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
            guard let latest = self.hooks.latestContext(), latest.context.field == field else { return }
            let policy = self.hooks.policy(latest.context.app.bundleID, latest.context.urlHost)
            self.locateTypedTextIfNeeded(latest.context, geometry: latest.geometry, policy: policy)
        }
    }

    /// Looks for the caret on screen when the reader could only estimate it (`TypedTextLocator`):
    /// on the schedule `LookSchedule.delay` sets: right away while nothing places it, else at most
    /// every `LookSchedule.relocateInterval` while typing, each once the text has sat still.
    func locateTypedTextIfNeeded(_ context: TextContext, geometry: CaretGeometry, policy: AppPolicy) {
        if Self.isDocsBox(geometry, context: context) {
            locateDocsLineIfNeeded(context, geometry: geometry, policy: policy)
            return
        }
        let wouldLocate = CaretPlacement.canPlace(geometry, context: context) && TypedTextAnchor.isEligible(before: context.before)
        // Screen context off here: the card offers to turn it on (once per app).
        hooks.screenCard(context, geometry, policy, wouldLocate)
        guard hooks.screenOn(policy), wouldLocate, let frame = geometry.fieldFrame else { return }
        let now = ContinuousClock.now
        if typedAt?.field != context.field || typedAt?.text != context.before {
            typedAt = (context.field, context.before, now)
        }
        let live = liveCaret?.field == context.field ? liveCaret?.caret : nil
        let placed = anchoredGeometry(geometry, context: context).quality == .derived
        // Already seen at exactly this text: nothing to look for.
        if placed, live?.text == context.before, live?.fieldHeight == frame.height { return }
        let delay = LookSchedule.delay(
            sinceLastLook: lastLocate.flatMap { $0.field == context.field ? now - $0.at : nil },
            placed: placed, hasLiveLook: live != nil,
            misses: lookMisses?.field == context.field ? lookMisses?.count ?? 0 : 0,
            sinceTyped: typedAt.map { now - $0.at })
        guard delay == .zero, locating == nil else {
            scheduleLook(field: context.field, after: max(delay, LookSchedule.settle))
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
            guard let latest = self.hooks.latestBefore(), latest.field == field, latest.before.hasPrefix(text) else { return }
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
                    self.scheduleLook(field: field, after: LookSchedule.retryDelay)
                }
            }
            self.hooks.redraw(field)
        }
    }

    // MARK: Google Docs

    /// True for Google Docs' hidden input box (`DocsCanvas`).
    static func isDocsBox(_ geometry: CaretGeometry, context: TextContext) -> Bool {
        DocsCanvas.isHiddenInputBox(urlHost: context.urlHost, fieldFrame: geometry.fieldFrame,
                                    displays: NSScreen.screens.map(\.frame))
    }

    /// Docs carets inside a paragraph (crunch job 69): found on screen from the text on both sides
    /// of the caret. On by default (the user, 2026-12-02); off with `defaults write <bundle id>
    /// HunchDocsMidParagraph -bool NO` or `HUNCH_DOCS_MID_PARAGRAPH=0`.
    static let docsMidParagraph: Bool = {
        if let env = ProcessInfo.processInfo.environment["HUNCH_DOCS_MID_PARAGRAPH"] { return env == "1" }
        return UserDefaults.standard.object(forKey: "HunchDocsMidParagraph") as? Bool ?? true
    }()

    /// The caret after the paragraph's text on the line found on screen; "nowhere" (no ghost)
    /// until that line is found (`CaretPlacement.docs`).
    private func docsGeometry(_ geometry: CaretGeometry, context: TextContext) -> CaretGeometry {
        placement(geometry, context: context).docs(geometry, context: context)
    }

    /// Looks for the caret's line on the Docs page when there is no anchor for this field, the
    /// anchor stopped holding, or a while has passed (the page may have scrolled).
    private func locateDocsLineIfNeeded(_ context: TextContext, geometry: CaretGeometry, policy: AppPolicy) {
        // The capture only places the caret (a few numbers are kept, never its text), and Docs has
        // no other way to show where the caret is.
        // Screen context off: the window isn't captured (job 121; suggestions are off there too).
        guard locating == nil, hooks.screenOn(policy),
              !DocsCanvas.isBrailleOff(before: context.before, after: context.after) else { return }
        let paragraph = DocsCanvas.paragraphBefore(context.before)
        guard paragraph.filter({ !$0.isWhitespace }).count >= DocsCanvas.minimumLineCharacters else { return }
        let holds = docsGeometry(geometry, context: context).quality == .derived
        let since = lastLocate.flatMap { $0.field == context.field ? ContinuousClock.now - $0.at : nil }
        // A line whose alignment isn't known yet is looked at again sooner: a centered one (Slides
        // titles) drifts by half of what is typed until a second look shows it.
        let settled = holds && (docsAnchor?.anchor.alignmentKnown ?? false)
        guard LookSchedule.docsLookDue(sinceLastLook: since, settled: settled) else { return }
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
            guard self.hooks.latestBefore()?.field == field else { return }
            // The page scrolled while looking: the capture may show it mid-way. The look after the
            // scroll settles counts instead.
            guard self.docsScrolls == scrolls else { return }
            SuggestionCoordinator.perf("docs locate: \(anchor == nil ? "not found" : "found") size=\(anchor.map { String(format: "%.1f", $0.pointSize) } ?? "-")")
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
            self.hooks.redraw(field)
        }
    }

    /// `anchor` with the alignment two looks at the same line show, else the one known before.
    private static func withAlignment(_ anchor: DocsLineAnchor, previous: DocsLineAnchor) -> DocsLineAnchor {
        var anchor = anchor
        if let seen = DocsCaretLocator.alignment(previous: previous, current: anchor) {
            anchor.alignment = seen
            anchor.alignmentKnown = true
            if seen != .left { SuggestionCoordinator.perf("docs locate: line aligned \(seen.rawValue)") }
        } else if abs(previous.baseline - anchor.baseline) < 2 {  // same line: keep what was known
            anchor.alignment = previous.alignment
            anchor.alignmentKnown = previous.alignmentKnown
        }
        return anchor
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
    func watchDocsScroll(_ on: Bool) {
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
        guard let (context, _) = hooks.latestContext() else { return }
        let field = context.field
        // The first event of a burst: only scrolling over the host's window moves the page.
        if docsScrollSettle == nil {
            guard let window = Self.frontWindowFrame(pid: field.pid), window.contains(NSEvent.mouseLocation) else { return }
        }
        docsScrolls += 1
        if docsAnchor?.field == field {
            docsAnchor = nil
            hooks.redraw(field)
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
            guard let (latest, raw) = self.hooks.latestContext(), latest.field == field,
                  Self.isDocsBox(raw, context: latest) else { return }
            self.lastLocate = nil
            self.locateDocsLineIfNeeded(latest, geometry: raw,
                                        policy: self.hooks.policy(latest.app.bundleID, latest.urlHost))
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
}
