import Foundation
import Testing
import HunchCore
@testable import HunchSettingsStore

/// Where a `hunch://settings?setting=` link lands.
@Suite struct SettingsJumpTargetTests {
    @Test func knownRowsAndPlaceSettings() {
        let s = HunchSettings()
        #expect(SettingsSearch.jumpTarget("general.openAtLogin", settings: s) == "general.openAtLogin")
        #expect(SettingsSearch.jumpTarget("apps.insertion", settings: s) == "apps.insertion")
        #expect(SettingsSearch.jumpTarget("general.nope", settings: s) == nil)
        #expect(SettingsSearch.jumpTarget("apps.nope", settings: s) == nil)
    }

    @Test func hiddenRowGoesToItsSwitch() {
        var s = HunchSettings()
        s.dictation.enabled = false
        #expect(SettingsSearch.jumpTarget("dictation.cleanupOn", settings: s) == "dictation.enabled")
        s.dictation.enabled = true
        #expect(SettingsSearch.jumpTarget("dictation.cleanupOn", settings: s) == "dictation.cleanupOn")
    }

    @Test func movedAnchorsStillLand() {
        // Rows that left General (2026-12-02) and Screen text amount keep working in older links.
        var s = HunchSettings()
        s.enabled = true
        s.dictation.enabled = true
        #expect(SettingsSearch.jumpTarget("general.length", settings: s) == "suggestions.length")
        #expect(SettingsSearch.jumpTarget("general.cleanupOn", settings: s) == "dictation.cleanupOn")
        #expect(SettingsSearch.jumpTarget("general.suggestions", settings: s) == "suggestions.enabled")
        #expect(SettingsSearch.jumpTarget("personalization.screenAmount", settings: s) == "suggestions.screenAmount")
        s.dictation.enabled = false
        #expect(SettingsSearch.jumpTarget("general.cleanupOn", settings: s) == "dictation.enabled")
        // Every old name points at a row that exists.
        let anchors = Set(SettingsSearch.entries.map(\.anchor))
        for (old, new) in SettingsSearch.movedAnchors {
            #expect(anchors.contains(new), "\(old) → \(new)")
            #expect(!anchors.contains(old), "\(old) is still a row")
        }
    }

    @Test func everyAnchorFitsTheLinkShape() {
        // Every row must be reachable by a link, so anchors keep the `pane.name` shape the parser accepts.
        let anchors = SettingsSearch.entries.map(\.anchor) + SettingsSearch.placeSettings.map(\.anchor)
        for anchor in anchors {
            #expect(HunchURLCommand.validate(
                URL(string: "hunch://settings?select=a.b&setting=\(anchor)")!, siteKey: { _ in nil }) != nil)
            if case .failure(let r)? = HunchURLCommand.validate(
                URL(string: "hunch://settings?setting=\(anchor)")!, siteKey: { _ in nil }),
               !anchor.hasPrefix("apps.") {
                Issue.record("\(anchor): \(r)")
            }
        }
    }
}
