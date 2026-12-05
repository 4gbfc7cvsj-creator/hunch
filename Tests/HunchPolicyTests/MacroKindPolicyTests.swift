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
