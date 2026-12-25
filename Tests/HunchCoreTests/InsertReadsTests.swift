import Foundation
import Testing
@testable import HunchCore

@Suite struct InsertReadsTests {
    /// Macros work with the general Suggestions switch off, so a macro's insert must still see the field (review: model
    /// commands fell back to the clipboard with Suggestions off).
    @Test func insertReadsFollowSuggestionsOrMacros() {
        for suggestions in [false, true] {
            for appSuggestions in [false, true] {
                for macros in [false, true] {
                    for appMacros in [nil, false, true] as [Bool?] {
                        var s = HunchSettings()
                        s.enabled = suggestions
                        s.macros.enabled = macros
                        var p = AppPolicy()
                        p.enabled = appSuggestions
                        p.macrosEnabled = appMacros
                        let expected = appSuggestions && (suggestions || (macros && appMacros != false))
                        #expect(MacroGate.allows(settings: s, policy: p) == (appSuggestions && macros && appMacros != false))
                        #expect(InsertReadGate.allows(settings: s, policy: p) == expected)
                    }
                }
            }
        }
    }

    private let app = AppIdentity(bundleID: "com.example.notes", pid: 7, localizedName: "Notes")
    private func read(_ before: String, after: String = "", element: Int = 1, generation: UInt32 = 1,
                      selection: Int = 0, marked: Bool = false) -> TextContext {
        TextContext(app: app, field: FieldID(pid: 7, elementHash: element, generation: generation), before: before,
                    after: after, selectionLength: selection, hasMarkedText: marked, contentSignature: 0)
    }

    @Test func directCommandWaitsOnlyWhileTheFieldIsUntouched() {
        let start = read("hello wrld /fix")
        #expect(DirectCommandWatch.stillWaiting(started: start, read: read("hello wrld /fix")))
        #expect(DirectCommandWatch.stillWaiting(started: start, read: read("hello wrld /fix", generation: 2)))
        #expect(!DirectCommandWatch.stillWaiting(started: start, read: read("hello wrld /fixx")))
        #expect(!DirectCommandWatch.stillWaiting(started: start, read: read("hello wrld /fi", after: "x")))
        #expect(!DirectCommandWatch.stillWaiting(started: start, read: read("hello wrld /fix", element: 2)))
        #expect(!DirectCommandWatch.stillWaiting(started: start, read: read("hello wrld /fix", selection: 3)))
        #expect(!DirectCommandWatch.stillWaiting(started: start, read: read("hello wrld /fix", marked: true)))
    }
}
