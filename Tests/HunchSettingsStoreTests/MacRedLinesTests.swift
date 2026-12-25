import Foundation
import Testing
@testable import HunchSettingsStore

/// In a domain made for the test; the Mac's real setting is never read or written.
@Suite struct MacRedLinesTests {
    private func with(_ before: Bool?, _ body: (MacRedLines, () -> Bool?, (Bool?) -> Void) -> Void) {
        // A path as the name keeps the files out of the user's Preferences folder: macOS writes them late, so
        // deleting them there afterwards doesn't stick.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hunch-redlines-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = folder.appendingPathComponent("prefs").path
        let memory = UserDefaults(suiteName: name + "-memory")!
        func set(_ v: Bool?) {
            CFPreferencesSetValue(MacRedLines.key as CFString, v as CFPropertyList?, name as CFString,
                                  kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        }
        func get() -> Bool? {
            CFPreferencesCopyValue(MacRedLines.key as CFString, name as CFString,
                                   kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? Bool
        }
        defer {
            set(nil)
            memory.removePersistentDomain(forName: name + "-memory")
            try? FileManager.default.removeItem(at: folder)
        }
        set(before)
        body(MacRedLines(domain: name as CFString, memory: memory), get, set)
    }

    @Test func offByDefault() {
        with(nil) { lines, get, _ in
            #expect(!lines.areHidden)
            lines.setHidden(false)
            #expect(get() == nil)
        }
    }

    @Test(arguments: [nil, true] as [Bool?]) func turningOffPutsBackWhatWasThere(_ before: Bool?) {
        with(before) { lines, get, _ in
            lines.setHidden(true)
            #expect(lines.areHidden)
            lines.setHidden(true) // again: what's remembered stays the value from before Hunch
            lines.setHidden(false)
            #expect(!lines.areHidden)
            #expect(get() == before)
        }
    }

    @Test func alreadyHiddenBySomethingElseCanBeTurnedOff() {
        with(false) { lines, get, _ in
            #expect(lines.areHidden)
            lines.setHidden(false)
            #expect(get() == nil)
        }
    }

    @Test func aChangeMadeElsewhereWins() {
        with(nil) { lines, get, set in
            lines.setHidden(true)
            set(true) // another app turned the lines back on
            #expect(!lines.areHidden)
            lines.setHidden(true)
            lines.setHidden(false)
            #expect(get() == true)
        }
    }
}
