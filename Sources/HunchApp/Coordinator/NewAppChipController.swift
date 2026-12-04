import AppKit
import HunchCore
import HunchOverlay
import HunchPolicy

/// Shows and answers the new-app chip (`NewAppChip`) for the coordinator: on the first suggestion or
/// fix in an app Hunch listed with "Add apps automatically" on (a browser's on any site), until × / a
/// switch / the settings button / a quiet yes. Switching to another app only hides it.
@MainActor
final class NewAppChipController {
    struct Hooks {
        var places: KnownPlacesStore
        var settings: () -> HunchSettings
        /// The place's own saved settings (no layers below).
        var ownPatch: (PolicyKey) -> AppPolicyPatch
        /// Saves the place's own settings (an empty patch removes them).
        var setOwnPatch: (PolicyKey, AppPolicyPatch) -> Void
        var openSettings: (PolicyKey) -> Void
        /// Another Hunch card is up (the Docs braille hint): no chip meanwhile.
        var otherCardShowing: () -> Bool = { false }
    }

    var hooks: Hooks?
    private let panel = NewAppChipPanel()
    /// The place the chip is up for, the field it sits by, and the switches' states when it opened.
    private var shown: (key: PolicyKey, bundleID: String, field: FieldID, suggestions: Bool?, autocorrect: Bool?)?
    /// The place's own patch before the chip changed anything (a switch flipped back restores it).
    private var original: AppPolicyPatch?

    var isShowing: Bool { panel.isShowing }

    /// The chip's place: the app (in a browser, the browser, whatever site).
    static func key(bundleID: String, urlHost: String?) -> PolicyKey? {
        NewAppChip.target(bundleID: bundleID)
    }

    /// Every read: hides the chip when the app changed, follows the field when it changed.
    func noteContext(_ context: TextContext, geometry: CaretGeometry) {
        guard let s = shown else { return }
        guard Self.key(bundleID: context.app.bundleID, urlHost: context.urlHost) == s.key else {
            hide()
            return
        }
        if s.field != context.field {
            shown?.field = context.field
            panel.place(field: Self.usableFrame(geometry.fieldFrame),
                        window: SuggestionCoordinator.frontWindowFrame(pid: context.field.pid))
        }
    }

    /// Focus left text: hidden when it went to another app (or Hunch's own windows).
    func noteBlocked(app: AppIdentity?) {
        guard let s = shown, app?.bundleID != s.bundleID else { return }
        hide()
    }

    /// The general switch went off, or Hunch paused: the chip goes, still pending.
    func hide() {
        shown = nil
        original = nil
        if panel.isShowing { panel.hide() }
    }

    /// A suggestion or fix was shown or made in this context: the chip, if this place has one pending.
    func trigger(_ context: TextContext, geometry: CaretGeometry, policy: AppPolicy) {
        guard let hooks, let key = Self.key(bundleID: context.app.bundleID, urlHost: context.urlHost) else { return }
        if shown?.key == key, panel.isShowing { return }
        let settings = hooks.settings()
        let suggestions: Bool? = settings.enabled ? policy.enabled : nil
        let autocorrect: Bool? = settings.autocorrectEnabled ? policy.autocorrectEnabled : nil
        guard NewAppChip.shouldShow(enabled: settings.addAppsAutomatically,
                                    pending: hooks.places.chipProgress(key) != nil,
                                    suggestionsShown: suggestions != nil, autocorrectShown: autocorrect != nil,
                                    otherCardShowing: hooks.otherCardShowing()) else { return }
        let name = context.app.localizedName ?? context.app.bundleID
        shown = (key, context.app.bundleID, context.field, suggestions, autocorrect)
        original = nil
        panel.show(.init(placeName: name, suggestions: suggestions, autocorrect: autocorrect, icon: settings.menuBarIcon),
                   field: Self.usableFrame(geometry.fieldFrame),
                   window: SuggestionCoordinator.frontWindowFrame(pid: context.field.pid)) { [weak self] action in
            self?.handle(action, key: key)
        }
        SuggestionCoordinator.perf("new-app chip shown")
    }

    /// A suggestion was accepted there.
    func noteAccepted(bundleID: String, urlHost: String?) {
        guard let hooks, let key = Self.key(bundleID: bundleID, urlHost: urlHost) else { return }
        if hooks.places.updateChip(key, { $0.notingAccepted() }), shown?.key == key { hide() }
    }

    /// A fix moment made (+1) or taken back (−1) there.
    func noteFix(_ delta: Int, bundleID: String, urlHost: String?) {
        guard let hooks, let key = Self.key(bundleID: bundleID, urlHost: urlHost) else { return }
        if hooks.places.updateChip(key, { $0.notingFix(delta) }), shown?.key == key { hide() }
    }

    private func handle(_ action: NewAppChipPanel.Action, key: PolicyKey) {
        guard let hooks else { return }
        switch action {
        case .close:
            // Closed with suggestions left on: the app may get the one-time style keys hint later.
            if case .app(let bundleID) = key, shown?.suggestions == true, hooks.ownPatch(key).enabled != false {
                var apps = UserDefaults.standard.stringArray(forKey: StyleKeysHint.eligibleAppsKey) ?? []
                if !apps.contains(bundleID) { apps.append(bundleID) }
                UserDefaults.standard.set(apps, forKey: StyleKeysHint.eligibleAppsKey)
            }
            hooks.places.answerChip(key)
            shown = nil
            original = nil
        case .openSettings:
            hooks.places.answerChip(key)
            shown = nil
            original = nil
            hooks.openSettings(key)
        case .suggestions(let on):
            setFeature(key, on: on, initial: shown?.suggestions) { $0.enabled = $1 } read: { $0.enabled }
        case .autocorrect(let on):
            setFeature(key, on: on, initial: shown?.autocorrect) { $0.autocorrectEnabled = $1 } read: { $0.autocorrectEnabled }
        }
    }

    /// A switch flipped: the place's own value; flipped back to how it opened, what was saved before.
    private func setFeature(_ key: PolicyKey, on: Bool, initial: Bool?,
                            write: (inout AppPolicyPatch, Bool?) -> Void, read: (AppPolicyPatch) -> Bool?) {
        guard let hooks else { return }
        let own = hooks.ownPatch(key)
        if original == nil { original = own }
        var next = own
        write(&next, on == initial ? original.flatMap(read) : on)
        hooks.setOwnPatch(key, next)
        // Answered; the chip stays until × or leaving, so the switch can go back.
        hooks.places.answerChip(key)
    }

    /// A field frame that is on a screen (Safari's Docs box is off screen).
    private static func usableFrame(_ frame: CGRect?) -> CGRect? {
        frame.flatMap { f in NSScreen.screens.contains { $0.frame.intersects(f) } ? f : nil }
    }
}
