import AppKit
import HunchCore
import HunchDecode

// Composition root. M1 skeleton: a menu-bar agent that reports permission status.
// The SuggestionCoordinator is wired in M1 step 12 (design §10).

// Before anything opens a file: carry the user's data over from the app's old name.
RenameMigration.runAtLaunch()

// Crunch job 51, off by default: mid-word learned words match after the healed space.
MidWordBiasFix.enabled = ProcessInfo.processInfo.environment["HUNCH_MIDWORD_BIAS_FIX"] == "1"
    || UserDefaults.standard.bool(forKey: "HunchMidWordBiasFix")
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
EditMenu.install()
AutocorrectPageSnapshot.writeIfRequested()
AppsGridSnapshot.writeIfRequested()
EffectsGridSnapshot.writeIfRequested()
ModelsPaneSnapshot.writeIfRequested()
SettingsPanesSnapshot.writeIfRequested()
app.run()
