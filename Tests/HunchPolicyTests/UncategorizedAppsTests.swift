import Foundation
import HunchCore
import Testing
@testable import HunchPolicy

/// Job 19 (app-categories): apps Hunch adds under No category start off; known apps go to their
/// category; apps the user added follow the general settings; sites follow their browser; Terminals.
@Suite struct UncategorizedAppsTests {
    private func resolver(_ patches: [PolicyKey: AppPolicyPatch] = [:],
                          origins: [PolicyKey: PlaceOrigin] = [:],
                          fallback: PlaceOrigin = .automatic) -> DefaultPolicyResolver {
        DefaultPolicyResolver(completionsEnabledByDefault: true, userPatches: { patches },
                              placeOrigin: { origins[$0] ?? fallback })
    }

    private let unknown = "com.example.someapp"

    @Test func appHunchAddedWithUnknownIDStartsOff() {
        let p = resolver().resolve(bundleID: unknown, urlHost: nil).policy
        #expect(!p.enabled)
        #expect(!p.autocorrectEnabled)
        #expect(!p.suggestedRepliesAllowed)
        #expect(!p.emojiSearchEnabled && !p.emoticonEmojiEnabled)
        #expect(!p.smartQuotesEnabled && !p.appliesTextReplacements)
        #expect(!p.listsOnTyping)
    }

    @Test func blockedByTheGateOnceListed() {
        let r = resolver().resolve(bundleID: unknown, urlHost: nil)
        let probe = SystemProbe(secureEventInputEnabled: false, secureInputOwnerPID: nil,
                                frontmost: AppIdentity(bundleID: unknown, pid: 42, localizedName: "X"), ownPID: 1,
                                trackingPaused: false, globallyEnabled: true, autocorrectActive: true)
        #expect(DefaultSecureGate().evaluateSystem(probe, policy: r) == .block(.appDisabled))
    }

    @Test func notListedYetIsDormantSoTypingCanListIt() {
        let r = resolver(fallback: .unlisted).resolve(bundleID: unknown, urlHost: nil)
        #expect(!r.policy.enabled && !r.policy.autocorrectEnabled)
        #expect(r.policy.listsOnTyping)
        let probe = SystemProbe(secureEventInputEnabled: false, secureInputOwnerPID: nil,
                                frontmost: AppIdentity(bundleID: unknown, pid: 42, localizedName: "X"), ownPID: 1,
                                trackingPaused: false, globallyEnabled: true, autocorrectActive: true)
        #expect(DefaultSecureGate().evaluateSystem(probe, policy: r) == .allow)
    }

    @Test func removedAppStaysOffAndIsNotDormant() {
        let p = resolver(fallback: .removed).resolve(bundleID: unknown, urlHost: nil).policy
        #expect(!p.enabled && !p.listsOnTyping)
    }

    @Test func knownIDGoesToItsCategory() {
        // Messages, added automatically by a new user, is in Chats with the Chats rules.
        let p = resolver().resolve(bundleID: "com.apple.MobileSMS", urlHost: nil)
        #expect(p.policy.enabled)
        #expect(p.policy.autoCapitalizationAllowed == false)
        #expect(p.sources.contains(.category(name: CategoryNames.chats)))
    }

    @Test func appAddedByHandUnderNoCategoryUsesGeneralSettings() {
        let p = resolver(fallback: .manual).resolve(bundleID: unknown, urlHost: nil).policy
        #expect(p.enabled && p.autocorrectEnabled && p.suggestedRepliesAllowed)
    }

    @Test func explicitNoCategoryUsesGeneralSettings() {
        var none = AppPolicyPatch(); none.appCategory = ""
        let p = resolver([.app(bundleID: unknown): none]).resolve(bundleID: unknown, urlHost: nil).policy
        #expect(p.enabled && p.autocorrectEnabled)
    }

    @Test func draggedIntoACategoryFollowsIt() {
        var work = AppPolicyPatch(); work.appCategory = CategoryNames.work
        let r = resolver([.app(bundleID: unknown): work]).resolve(bundleID: unknown, urlHost: nil)
        #expect(r.policy.enabled && r.policy.autocorrectEnabled)
        #expect(r.policy.writeShape == .email)
    }

    @Test func ownChoicesApplyOnTopOfOff() {
        var own = AppPolicyPatch(); own.enabled = true
        let p = resolver([.app(bundleID: unknown): own]).resolve(bundleID: unknown, urlHost: nil).policy
        #expect(p.enabled)
        #expect(!p.autocorrectEnabled)
    }

    @Test func seededAndBrowserAppsAreKnown() {
        for id in ["com.apple.Safari", "org.mozilla.firefox", "com.google.Chrome", "com.apple.systempreferences"] {
            #expect(resolver().resolve(bundleID: id, urlHost: nil).policy.enabled, "\(id)")
        }
        // A code editor keeps its built-in rule (off until switched on), not the all-off layer.
        let xcode = resolver().resolve(bundleID: "com.apple.dt.Xcode", urlHost: nil).policy
        #expect(!xcode.enabled && xcode.autocorrectEnabled)
    }

    @Test func siteUnderNoCategoryFollowsItsBrowser() {
        var browserOff = AppPolicyPatch(); browserOff.autocorrectEnabled = false
        let r = resolver([.app(bundleID: "com.google.Chrome"): browserOff])
        for browser in ["com.apple.Safari", "com.google.Chrome"] {
            let site = r.resolve(bundleID: browser, urlHost: "example.org").policy
            let app = r.resolve(bundleID: browser, urlHost: nil).policy
            #expect(site == app, "\(browser)")
            #expect(site.enabled)
        }
    }

    @Test func everyTerminalIsInTerminalsWithShellAndAutocorrectOff() {
        for id in Seeds.terminals {
            let r = resolver().resolve(bundleID: id, urlHost: nil)
            #expect(r.sources.contains(.category(name: CategoryNames.terminals)), "\(id)")
            #expect(r.policy.shellCommandMode == .never, "\(id)")
            #expect(!r.policy.autocorrectEnabled, "\(id)")
            #expect(r.policy.enabled, "\(id)")
        }
        #expect(Set(AutoCategories.terminalApps).isSuperset(of: ["com.apple.Terminal", "com.googlecode.iterm2"]))
        for id in Seeds.terminals { #expect(AutoCategories.builtIn.apps[id] == CategoryNames.terminals) }
    }

    @Test func terminalOwnChoicesWin() {
        var own = AppPolicyPatch(); own.shellCommandMode = .always; own.autocorrectEnabled = true
        let p = resolver([.app(bundleID: "com.googlecode.iterm2"): own])
            .resolve(bundleID: "com.googlecode.iterm2", urlHost: nil).policy
        #expect(p.shellCommandMode == .always && p.autocorrectEnabled)
    }

    @Test func terminalExplicitlyInAIStaysInAI() {
        var ai = AppPolicyPatch(); ai.appCategory = CategoryNames.ai
        let r = resolver([.app(bundleID: "com.apple.Terminal"): ai]).resolve(bundleID: "com.apple.Terminal", urlHost: nil)
        #expect(r.sources.contains(.category(name: CategoryNames.ai)))
        #expect(r.policy.shellCommandMode == .automatic)
    }

    @Test func newInstallPutsTerminalInTerminals() {
        #expect(FirstLaunchPolicies.patches[.app(bundleID: "com.apple.Terminal")]?.appCategory == nil)
    }

    @Test func withoutOriginEveryAppFollowsGeneralSettings() {
        let r = DefaultPolicyResolver(completionsEnabledByDefault: true)
        #expect(r.resolve(bundleID: unknown, urlHost: nil).policy.enabled)
    }

    @Test func inheritedPolicyShowsOff() {
        let s = HunchSettings()
        #expect(!InheritedPolicy(bundleID: unknown, settings: s, startsOff: true).suggestions)
        #expect(InheritedPolicy(bundleID: unknown, settings: s).suggestions == s.enabled && s.completionsEnabledByDefault)
    }

    // MARK: Places list origin and migration

    private func tempFile() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("gt-places-\(UUID().uuidString).json")
    }

    @Test func originFromTheList() {
        let s = KnownPlacesStore(fileURL: nil)
        let a = PolicyKey.app(bundleID: "a"), b = PolicyKey.app(bundleID: "b"), c = PolicyKey.app(bundleID: "c")
        s.noteUsed(a); s.add(b); s.noteUsed(c); s.remove(c)
        #expect(s.origin(of: a) == .automatic)
        #expect(s.origin(of: b) == .manual)
        #expect(s.origin(of: c) == .removed)
        #expect(s.origin(of: .app(bundleID: "d")) == .unlisted)
    }

    @Test func existingListKeepsGeneralSettingsOnce() throws {
        // A list written by an older build (no migrations field): its automatic places become legacy.
        let url = tempFile()
        let old = """
        {"schemaVersion":1,"places":[{"key":{"app":{"bundleID":"com.example.old"}},"addedAt":"2026-11-01T00:00:00Z","manual":false}],"removed":[]}
        """
        try Data(old.utf8).write(to: url)
        let s = KnownPlacesStore(fileURL: url)
        #expect(s.origin(of: .app(bundleID: "com.example.old")) == .manual)
        // Saved on load, so the next launch doesn't mark new automatic places too.
        s.noteUsed(.app(bundleID: "com.example.new"))
        let again = KnownPlacesStore(fileURL: url)
        #expect(again.origin(of: .app(bundleID: "com.example.old")) == .manual)
        #expect(again.origin(of: .app(bundleID: "com.example.new")) == .automatic)
    }

    @Test func freshListMarksNothing() {
        let url = tempFile()
        let s = KnownPlacesStore(fileURL: url)
        s.noteUsed(.app(bundleID: "x"))
        #expect(KnownPlacesStore(fileURL: url).origin(of: .app(bundleID: "x")) == .automatic)
    }

    @Test func appRemovedBeforeTheUpdateKeepsGeneralSettings() throws {
        // An older build's list with an app removed with "−" (it still followed the general settings then).
        let url = tempFile()
        let old = """
        {"schemaVersion":1,"places":[],"removed":[{"app":{"bundleID":"com.example.gone"}}]}
        """
        try Data(old.utf8).write(to: url)
        let s = KnownPlacesStore(fileURL: url)
        let gone = PolicyKey.app(bundleID: "com.example.gone")
        #expect(s.origin(of: gone) == .manual)
        #expect(!UncategorizedApps.startsOff("com.example.gone", origin: s.origin(of: gone), categories: AppCategories()))
        // Saved on load (the list had only removed entries), so it holds on the next launch.
        #expect(KnownPlacesStore(fileURL: url).origin(of: gone) == .manual)
        // Still not listed or added back automatically.
        s.noteUsed(gone)
        #expect(!s.contains(gone))
    }

    @Test func removingAgainAfterTheUpdateFollowsTodaysRule() throws {
        let url = tempFile()
        let old = """
        {"schemaVersion":1,"places":[],"removed":[{"app":{"bundleID":"com.example.gone"}}]}
        """
        try Data(old.utf8).write(to: url)
        let s = KnownPlacesStore(fileURL: url)
        let gone = PolicyKey.app(bundleID: "com.example.gone")
        s.add(gone)
        s.remove(gone)
        #expect(s.origin(of: gone) == .removed)
        #expect(KnownPlacesStore(fileURL: url).origin(of: gone) == .removed)
    }
}
