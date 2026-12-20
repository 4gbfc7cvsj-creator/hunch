import Foundation
import HunchCore
import Testing
@testable import HunchPolicy

/// Screen context in effect (review 5, C5): the global Screen switch on and the app not turned off,
/// or the app's own setting turned On, which works with the global switch off. A category or a
/// built-in rule never turns it on over a global off.
struct ScreenContextOnHereTests {
    private func patch(_ edit: (inout AppPolicyPatch) -> Void) -> AppPolicyPatch {
        var p = AppPolicyPatch()
        edit(&p)
        return p
    }

    private func policy(_ user: [PolicyKey: AppPolicyPatch], app: String = "chat", host: String? = nil,
                        seeds: [PolicyKey: AppPolicyPatch] = [:]) -> AppPolicy {
        DefaultPolicyResolver(completionsEnabledByDefault: true, seeds: seeds, userPatches: { user },
                              automaticCategories: .none)
            .resolve(bundleID: app, urlHost: host).policy
    }

    @Test func defaultFollowsTheGlobalSwitch() {
        let p = policy([:])
        #expect(p.screenContextOn(globally: true))
        #expect(!p.screenContextOn(globally: false))
    }

    @Test func appsOwnOnWorksWithGlobalOff() {
        let p = policy([.app(bundleID: "chat"): patch { $0.screenContextAllowed = true }])
        #expect(p.screenContextSetOnHere)
        #expect(p.screenContextOn(globally: false))
    }

    @Test func appsOwnOffWinsWithGlobalOn() {
        let p = policy([.app(bundleID: "chat"): patch { $0.screenContextAllowed = false }])
        #expect(!p.screenContextOn(globally: true))
        #expect(!p.screenContextOn(globally: false))
    }

    @Test func siteOwnOnWorksWithGlobalOff() {
        let p = policy([.domain(pattern: "discord.com"): patch { $0.screenContextAllowed = true }],
                       app: "browser", host: "discord.com")
        #expect(p.screenContextOn(globally: false))
        // Another site in the same browser stays off.
        #expect(!policy([.domain(pattern: "discord.com"): patch { $0.screenContextAllowed = true }],
                        app: "browser", host: "example.com").screenContextOn(globally: false))
    }

    @Test func browsersOwnOnCoversItsSites() {
        let p = policy([.app(bundleID: "browser"): patch { $0.screenContextAllowed = true }],
                       app: "browser", host: "example.com")
        #expect(p.screenContextOn(globally: false))
    }

    @Test func categoryOrSeedOnDoesNotOverrideGlobalOff() {
        let user: [PolicyKey: AppPolicyPatch] = [
            .app(bundleID: "chat"): patch { $0.appCategory = "Work" },
            .category(name: "Work"): patch { $0.screenContextAllowed = true },
        ]
        #expect(!policy(user).screenContextOn(globally: false))
        let seeded = policy([:], seeds: [.app(bundleID: "chat"): patch { $0.screenContextAllowed = true }])
        #expect(!seeded.screenContextOn(globally: false))
    }

    @Test func siteOffOverAppOn() {
        let user: [PolicyKey: AppPolicyPatch] = [
            .app(bundleID: "browser"): patch { $0.screenContextAllowed = true },
            .domain(pattern: "bank.example"): patch { $0.screenContextAllowed = false },
        ]
        #expect(!policy(user, app: "browser", host: "bank.example").screenContextOn(globally: false))
        #expect(!policy(user, app: "browser", host: "bank.example").screenContextOn(globally: true))
    }

    @Test func screenDecisionFollowsTheRule() {
        var on = AppPolicy()
        on.screenContextSetOnHere = true
        #expect(ScreenContextDecision.shouldFetch(globallyEnabled: false, policy: on, permitted: true, trigger: .fieldFocused))
        #expect(!ScreenContextDecision.shouldFetch(globallyEnabled: false, policy: AppPolicy(), permitted: true,
                                                   trigger: .fieldFocused))
    }
}
