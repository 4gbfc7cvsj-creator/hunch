import Foundation

/// macOS's own red lines under misspelled words, on or off for every app that asks macOS about them.
///
/// macOS has no switch for this in System Settings, only a menu item per app. But standard text views and web
/// views (Notes, Mail, TextEdit, Safari) stop checking while the default `NSAllowContinuousSpellChecking` is
/// false, whatever the app's own menu item says. They read it when they open. Chrome, Electron
/// apps and Mac Catalyst apps such as Messages don't look at it. Spelling itself (`NSSpellChecker`, which autocorrect uses) isn't affected.
///
/// This is the one macOS setting Hunch writes, and only when the user flips the switch. The value from before
/// is kept in Hunch's own defaults, and turning the switch off puts exactly that back.
public struct MacRedLines {
    public static let key = "NSAllowContinuousSpellChecking"
    static let rememberedKey = "HunchRedLinesBefore"

    private let domain: CFString
    private let memory: UserDefaults

    /// The real setting, shared by all apps.
    public static var system: MacRedLines { MacRedLines(domain: kCFPreferencesAnyApplication, memory: .standard) }

    /// `domain`: where the setting is written; tests use a domain of their own.
    init(domain: CFString, memory: UserDefaults) {
        self.domain = domain
        self.memory = memory
    }

    /// The setting itself decides, not what Hunch remembers: something else may have changed it.
    public var areHidden: Bool { (value as? NSNumber)?.boolValue == false }

    public func setHidden(_ hidden: Bool) {
        guard hidden != areHidden else { return }
        if hidden {
            // An empty dictionary means "wasn't set", which is how macOS comes.
            memory.set(value.map { ["value": $0] } ?? [:], forKey: Self.rememberedKey)
            write(kCFBooleanFalse)
        } else {
            write(memory.dictionary(forKey: Self.rememberedKey)?["value"] as CFPropertyList?)
            memory.removeObject(forKey: Self.rememberedKey)
        }
    }

    private var value: CFPropertyList? {
        CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        return CFPreferencesCopyValue(Self.key as CFString, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }

    private func write(_ value: CFPropertyList?) {
        CFPreferencesSetValue(Self.key as CFString, value, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }
}
