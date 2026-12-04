import Foundation
import HunchCore
import Testing
@testable import HunchPolicy

/// Per-app "Fix quotes": nil follows the general setting (off by default); an app can turn it on or off.
struct FixQuotesPolicyTests {
    @Test func followsTheGeneralSettingUnlessSetHere() {
        var on = AppPolicyPatch()
        on.fixesQuotes = true
        var off = AppPolicyPatch()
        off.fixesQuotes = false
        let patches: [PolicyKey: AppPolicyPatch] = [.app(bundleID: "com.apple.Notes"): on,
                                                    .app(bundleID: "com.apple.TextEdit"): off]
        let resolver = DefaultPolicyResolver(completionsEnabledByDefault: true, userPatches: { patches })
        #expect(resolver.resolve(bundleID: "com.apple.Notes", urlHost: nil).policy.fixesQuotes == true)
        #expect(resolver.resolve(bundleID: "com.apple.TextEdit", urlHost: nil).policy.fixesQuotes == false)
        #expect(resolver.resolve(bundleID: "com.apple.Pages", urlHost: nil).policy.fixesQuotes == nil)
        #expect(!HunchSettings().autocorrectFixQuotes)
    }

    @Test func defaultLabelFollowsTheGeneralSetting() {
        var s = HunchSettings()
        #expect(!InheritedPolicy(bundleID: "com.apple.Notes", settings: s).fixesQuotes)
        s.autocorrectFixQuotes = true
        #expect(InheritedPolicy(bundleID: "com.apple.Notes", settings: s).fixesQuotes)
    }

    @Test func savedValuesDecode() throws {
        let old = try JSONDecoder().decode(AppPolicyPatch.self, from: Data(#"{"fixAutomaticallyAllowed":false}"#.utf8))
        #expect(old.fixesQuotes == nil)
        let set = try JSONDecoder().decode(AppPolicyPatch.self, from: Data(#"{"fixesQuotes":true}"#.utf8))
        #expect(set.fixesQuotes == true)
    }
}
