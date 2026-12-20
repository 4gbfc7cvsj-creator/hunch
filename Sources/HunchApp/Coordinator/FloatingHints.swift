import AppKit
import Carbon.HIToolbox
import Foundation
import HunchCore
import HunchInput
import HunchOverlay
import HunchScreen
import HunchSession

/// The coordinator's one-time hints that point at a field: the style keys hint on a suggestion, and
/// the Docs braille hint (with its steps into Docs' Accessibility settings).
@MainActor
final class FloatingHints {
    struct Hooks {
        /// The focused field's last read and its geometry as the reader gave it.
        var latestContext: () -> (context: TextContext, geometry: CaretGeometry)? = { nil }
        /// The new-app chip or the Screen card is up.
        var otherCardShowing: () -> Bool = { false }
        /// The braille hint takes over: the new-app chip and the Screen card go.
        var hideOtherCards: () -> Void = {}
    }

    var hooks = Hooks()
    private let settings: () -> HunchSettings
    private let styleKeysHint = StyleKeysHintPanel()
    private let docsBrailleHint = DocsBrailleHintPanel()
    private var brailleOpen: Task<Void, Never>?

    init(settings: @escaping () -> HunchSettings) {
        self.settings = settings
    }

    /// Focus left every field Hunch serves: both hints go, and the braille card's key steps stop.
    func hideAll() {
        brailleOpen?.cancel()
        brailleOpen = nil
        if docsBrailleHint.isShowing { docsBrailleHint.hide() }
        if styleKeysHint.isShowing { styleKeysHint.hide() }
    }

    // MARK: Style keys hint

    /// The one-time style keys hint (`StyleKeysHint`) on the suggestion just shown, in an app where the
    /// new-app chip was closed with suggestions left on. It stays until Got It (the hint is then done) or focus
    /// leaves the fields Hunch serves (it comes back on a later suggestion).
    func showStyleKeysIfNeeded(on ghost: GhostState?) {
        guard !styleKeysHint.isShowing, let ghost else { return }
        let defaults = UserDefaults.standard
        let eligible = (defaults.stringArray(forKey: StyleKeysHint.eligibleAppsKey) ?? []).contains(ghost.app.bundleID)
        let settings = settings()
        guard StyleKeysHint.shouldShow(shown: defaults.bool(forKey: StyleKeysHint.shownKey), eligibleApp: eligible,
                                       stylesUsable: !SuggestionStyleRing.usable(settings.suggestionStyles).isEmpty,
                                       otherCardShowing: hooks.otherCardShowing() || docsBrailleHint.isShowing)
        else { return }
        let caret = ghost.geometry.caretRect
        let body = StyleKeysHint.body(next: settings.bindings.styleNext?.displayName,
                                      previous: settings.bindings.stylePrevious?.displayName)
        // Done once answered (Got It); hidden by a focus change before that, it shows again on a later suggestion.
        styleKeysHint.show(topLeft: CGPoint(x: caret.minX, y: caret.minY - 8), body: body,
                           icon: settings.menuBarIcon, onDismiss: { defaults.set(true, forKey: StyleKeysHint.shownKey) })
        SuggestionCoordinator.perf("style-keys hint shown")
    }

    // MARK: Docs braille hint

    var isDocsBrailleShowing: Bool { docsBrailleHint.isShowing }

    /// The one-time hint (`DocsBrailleHint`, off by default) while the focused Docs box holds only
    /// Docs' placeholder; hidden again once text shows up or focus leaves Docs.
    func showDocsBrailleIfNeeded(_ context: TextContext, geometry: CaretGeometry, suggestionsOn: Bool) {
        let isDocs = CaretLocator.isDocsBox(geometry, context: context)
            && DocsBrailleHint.isDocsDocument(windowTitle: context.windowTitle)
        let off = suggestionsOn && isDocs && DocsCanvas.isBrailleOff(before: context.before, after: context.after)
        guard off else {
            if docsBrailleHint.isShowing { docsBrailleHint.hide() }
            return
        }
        guard DocsBrailleHint.shouldShow(enabled: DocsBrailleHint.enabled,
                                         dismissed: UserDefaults.standard.bool(forKey: DocsBrailleHint.dismissedKey),
                                         brailleOff: off, alreadyShowing: docsBrailleHint.isShowing),
              let window = CaretLocator.frontWindowFrame(pid: context.field.pid) else { return }
        // Chrome's box sits at the editor's top-left; Safari's is off screen, so the window's.
        let box = geometry.fieldFrame.flatMap { frame in
            NSScreen.screens.contains { $0.frame.intersects(frame) } ? frame : nil
        }
        let topLeft = box.map { CGPoint(x: $0.minX + 24, y: $0.maxY - 24) }
            ?? CGPoint(x: window.minX + 120, y: window.maxY - 160)
        let markDismissed = { UserDefaults.standard.set(true, forKey: DocsBrailleHint.dismissedKey) }
        hooks.hideOtherCards()
        docsBrailleHint.show(topLeft: topLeft, icon: settings().menuBarIcon, onOpen: { [weak self] in
            markDismissed()
            self?.openDocsAccessibilitySettings(docsPID: context.field.pid)
        }, onDismiss: markDismissed)
        SuggestionCoordinator.perf("docs braille hint shown")
    }

    /// Opens Docs' Accessibility settings dialog through its menu search (Option-/, "accessibility",
    /// Return), so the user ticks the boxes there; nothing is toggled blind. Each key goes only while Docs'
    /// box still has focus in the front app and nothing holds secure input (`DocsBrailleHint.maySend`);
    /// a focus change cancels the rest (`hideAll`).
    private func openDocsAccessibilitySettings(docsPID: pid_t) {
        let poster = CGKeyEventPoster()
        brailleOpen?.cancel()
        brailleOpen = Task { @MainActor [weak self] in
            @MainActor func mayPost() -> Bool {
                guard let self, !Task.isCancelled else { return false }
                let stillDocs = self.hooks.latestContext().map {
                    $0.context.field.pid == docsPID && CaretLocator.isDocsBox($0.geometry, context: $0.context)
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
}
