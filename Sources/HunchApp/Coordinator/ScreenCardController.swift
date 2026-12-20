import AppKit
import CoreGraphics
import HunchCore
import HunchOverlay
import HunchScreen

/// Shows and answers the Screen card (`ScreenCard`) for the coordinator: in an app that reports no
/// caret position while screen context is off there, once per app, until × or the switch. Switching
/// to another app only hides it.
@MainActor
final class ScreenCardController {
    struct Hooks {
        var settings: () -> HunchSettings
        /// The place's own saved settings (no layers below).
        var ownPatch: (PolicyKey) -> AppPolicyPatch
        /// Saves the place's own settings (an empty patch removes them).
        var setOwnPatch: (PolicyKey, AppPolicyPatch) -> Void
        /// Another Hunch card is up (new-app chip, Docs hint): no card meanwhile.
        var otherCardShowing: () -> Bool = { false }
    }

    var hooks: Hooks?
    private let panel = ScreenCardPanel()
    private let defaults: UserDefaults
    /// The app the card is up for, and the field it sits by.
    private var shown: (key: PolicyKey, bundleID: String, field: FieldID)?
    /// The app's own screen setting before the card changed it (the switch flipped back restores it).
    private var original: Bool??

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var isShowing: Bool { panel.isShowing }

    private func answered(_ bundleID: String) -> Bool {
        (defaults.stringArray(forKey: ScreenCard.answeredKey) ?? []).contains(bundleID)
    }

    private func markAnswered(_ bundleID: String) {
        var apps = defaults.stringArray(forKey: ScreenCard.answeredKey) ?? []
        guard !apps.contains(bundleID) else { return }
        apps.append(bundleID)
        defaults.set(apps, forKey: ScreenCard.answeredKey)
    }

    /// Every read: hides the card when the app changed, follows the field when it changed.
    func noteContext(_ context: TextContext, geometry: CaretGeometry) {
        guard let s = shown else { return }
        // Another app, or another site in the browser: the card was about that place.
        guard context.app.bundleID == s.bundleID,
              ScreenCard.target(bundleID: context.app.bundleID, urlHost: context.urlHost) == s.key else {
            hide()
            return
        }
        if s.field != context.field {
            shown?.field = context.field
            panel.place(field: Self.usableFrame(geometry.fieldFrame),
                        window: CaretLocator.frontWindowFrame(pid: context.field.pid))
        }
    }

    /// Focus left text: hidden when it went to another app (or Hunch's own windows).
    func noteBlocked(app: AppIdentity?) {
        guard let s = shown, app?.bundleID != s.bundleID else { return }
        hide()
    }

    /// The general switch went off, or Hunch paused: the card goes, still pending.
    func hide() {
        shown = nil
        original = nil
        if panel.isShowing { panel.hide() }
    }

    /// A read where Hunch would find the caret on the screen if it could (`estimatedCaret`): the card,
    /// if screen context is off here and the app's card wasn't answered.
    func trigger(_ context: TextContext, geometry: CaretGeometry, policy: AppPolicy, estimatedCaret: Bool,
                 suggestionsOn: Bool) {
        guard let hooks, !(shown?.bundleID == context.app.bundleID && panel.isShowing) else { return }
        let settings = hooks.settings()
        let bundleID = context.app.bundleID
        let answerID = ScreenCard.answerID(bundleID: bundleID, urlHost: context.urlHost)
        guard ScreenCard.shouldShow(estimatedCaret: estimatedCaret,
                                    screenOn: policy.screenContextOn(globally: settings.screenContextEnabled),
                                    suggestionsOn: suggestionsOn, secure: policy.secureExcluded,
                                    answered: answered(answerID), otherCardShowing: hooks.otherCardShowing())
        else { return }
        let key = ScreenCard.target(bundleID: bundleID, urlHost: context.urlHost)
        shown = (key, bundleID, context.field)
        original = nil
        let name = key == .app(bundleID: bundleID) ? (context.app.localizedName ?? bundleID) : answerID
        panel.show(.init(placeName: name, on: false, icon: settings.menuBarIcon),
                   field: Self.usableFrame(geometry.fieldFrame),
                   window: CaretLocator.frontWindowFrame(pid: context.field.pid)) { [weak self] action in
            self?.handle(action, key: key, answerID: answerID)
        }
        SuggestionCoordinator.perf("screen card shown")
    }

    private func handle(_ action: ScreenCardPanel.Action, key: PolicyKey, answerID: String) {
        guard let hooks else { return }
        markAnswered(answerID)
        switch action {
        case .close:
            shown = nil
            original = nil
        case .screen(let on):
            var own = hooks.ownPatch(key)
            if original == nil { original = .some(own.screenContextAllowed) }
            // On: the app's own On (works with Screen Awareness off). Flipped back: what was saved before.
            own.screenContextAllowed = on ? true : (original ?? nil)
            hooks.setOwnPatch(key, own)
            if on, !CGPreflightScreenCaptureAccess() { ScreenContextProvider.requestPermission() }
        }
    }

    /// A field frame that is on a screen.
    private static func usableFrame(_ frame: CGRect?) -> CGRect? {
        frame.flatMap { f in NSScreen.screens.contains { $0.frame.intersects(f) } ? f : nil }
    }
}
