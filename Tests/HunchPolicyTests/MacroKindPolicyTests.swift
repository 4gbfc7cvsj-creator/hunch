import Foundation
import HunchCore
import Testing
@testable import HunchPolicy

// Apps & Sites → Macros: each kind's on/off and trigger, layered category < app, per kind.

private func patch(_ configure: (inout AppPolicyPatch) -> Void) -> AppPolicyPatch {
    var p = AppPolicyPatch()
    configure(&p)
    return p
}

@Test func macroKindsMergePerKindAcrossLayers() {
    let user: [PolicyKey: AppPolicyPatch] = [
        .category(name: "Work"): patch { $0.macroKinds = ["math": false, "ask": false]; $0.macroTriggers = ["units": ">"] },
        .app(bundleID: "a.mail"): patch { $0.appCategory = "Work"; $0.macroKinds = ["ask": true]; $0.macroTriggers = ["math": "="] },
    ]
    let r = DefaultPolicyResolver(completionsEnabledByDefault: true, seeds: [:], userPatches: { user },
                                  automaticCategories: .none)
    let p = r.resolve(bundleID: "a.mail", urlHost: nil).policy
    #expect(p.macroKinds == ["math": false, "ask": true])
    #expect(p.macroTriggers == ["units": ">", "math": "="])

    let effective = MacroSettings().effective(kinds: p.macroKinds, triggers: p.macroTriggers)
    #expect(effective.trigger(for: .math) == "")     // off here: the detector skips it
    #expect(effective.trigger(for: .units) == ">")
    #expect(effective.trigger(for: .ask) == "/")
}

@Test func inheritedMacroKindsShowCategoryThenGeneral() {
    var s = HunchSettings()
    s.macros.setOn(false, for: .dates)
    s.macros.setTrigger("=", for: .math)
    let work = patch { $0.macroKinds = ["snippets": false]; $0.macroTriggers = ["math": "#"] }
    let i = InheritedPolicy(bundleID: nil, settings: s, category: work)
    #expect(i.macroKinds[.dates] == false && i.macroKinds[.snippets] == false && i.macroKinds[.math] == true)
    #expect(i.macroTriggers[.math] == "#" && i.macroTriggers[.units] == "/")
    // Off in Settings → Macros is off everywhere.
    s.macros.enabled = false
    #expect(!InheritedPolicy(bundleID: nil, settings: s).macros)
}

@Test func startsOffAppsKeepAskOff() {
    let i = InheritedPolicy(bundleID: "x.unknown", settings: HunchSettings(), startsOff: true)
    #expect(i.macroKinds[.ask] == false && i.macroKinds[.math] == true)
}

@Test func categoryMigrationDropsMatchingMacroEntries() {
    var p = patch { $0.macroKinds = ["math": false, "ask": true]; $0.macroTriggers = ["units": ">"] }
    let category = patch { $0.macroKinds = ["math": false]; $0.macroTriggers = ["units": ">"] }
    CategoryMigration.clearMatching(&p, category)
    #expect(p.macroKinds == ["ask": true])
    #expect(p.macroTriggers == nil)
}

/// Macros never run where Hunch is off, judged like everything else: the site over its browser, a
/// category's Off, a pause in the app. The app's own Macros switch doesn't bring them back.
@Test func macrosFollowWhetherHunchIsOnHere() {
    let user: [PolicyKey: AppPolicyPatch] = [
        .app(bundleID: "a.browser"): patch { $0.enabled = false },
        .domain(pattern: "on.example.com"): patch { $0.enabled = true },
        .app(bundleID: "a.notes"): patch { $0.enabled = false; $0.macrosEnabled = true },
        .category(name: "Quiet"): patch { $0.enabled = false },
        .app(bundleID: "a.quiet"): patch { $0.appCategory = "Quiet" },
        .app(bundleID: "a.nomacros"): patch { $0.macrosEnabled = false },
        .domain(pattern: "off.example.com"): patch { $0.enabled = false },
    ]
    let r = DefaultPolicyResolver(completionsEnabledByDefault: true, seeds: [:], userPatches: { user },
                                  automaticCategories: .none)
    var settings = HunchSettings()
    func runs(_ app: String, _ host: String? = nil) -> Bool {
        MacroGate.allows(settings: settings, policy: r.resolve(bundleID: app, urlHost: host).policy)
    }
    #expect(runs("a.mail"))
    #expect(!runs("a.notes") && !runs("a.quiet") && !runs("a.nomacros"))
    #expect(!runs("a.browser") && runs("a.browser", "on.example.com"))
    #expect(runs("a.other") && !runs("a.other", "off.example.com"))

    r.setTemporaryOverride(bundleID: "a.mail", enabled: false, until: .distantFuture)
    #expect(!runs("a.mail"))
    r.clearTemporaryOverride(bundleID: "a.mail")

    // The general Suggestions switch alone doesn't stop them.
    settings.enabled = false
    #expect(runs("a.mail") && !runs("a.notes"))
}
