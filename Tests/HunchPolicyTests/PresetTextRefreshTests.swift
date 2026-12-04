import Foundation
import HunchCore
import Testing
@testable import HunchPolicy

struct PresetTextRefreshTests {
    func saved(_ notes: String?, tone: String? = nil) -> AppPolicyPatch {
        var p = AppPolicyPatch()
        p.customInstructions = notes
        p.tone = tone
        p.length = .long
        return p
    }

    @Test func uneditedOldTextsTakeTheNewPresets() {
        var patches: [PolicyKey: AppPolicyPatch] = [:]
        for (name, old) in PresetTextRefresh.oldNotes { patches[.category(name: name)] = saved(old) }
        PresetTextRefresh.migrate(&patches)
        for name in PresetTextRefresh.oldNotes.keys {
            let p = patches[.category(name: name)], preset = CategoryPresets.preset(named: name)
            #expect(p?.customInstructions == preset?.customInstructions, "\(name)")
            #expect(p?.tone == preset?.tone, "\(name)")
            #expect(p?.length == .long)   // other saved settings stay
        }
        #expect(patches[.category(name: "Chats")]?.tone == CategoryPresets.neutralChatsTone)
        #expect(patches[.category(name: "Work")]?.customInstructions == "Here I\u{2019}m mostly writing for work.")
    }

    @Test func editedTextsAndOwnTonesStay() {
        let edited = PresetTextRefresh.oldNotes["Work"]! + " I work in finance."
        var patches: [PolicyKey: AppPolicyPatch] = [.category(name: "work"): saved(edited),
                                                    .category(name: "Chats"): saved(PresetTextRefresh.oldNotes["Chats"]!, tone: "Warm")]
        PresetTextRefresh.migrate(&patches)
        #expect(patches[.category(name: "work")] == saved(edited))
        #expect(patches[.category(name: "Chats")]?.tone == "Warm")
        #expect(patches[.category(name: "Chats")]?.customInstructions == CategoryPresets.preset(named: "Chats")?.customInstructions)
    }

    @Test func oldTextInAnotherCategoryIsLeftAlone() {
        var patches: [PolicyKey: AppPolicyPatch] = [.category(name: "Work"): saved(PresetTextRefresh.oldNotes["Chats"]!)]
        PresetTextRefresh.migrate(&patches)
        #expect(patches[.category(name: "Work")]?.customInstructions == PresetTextRefresh.oldNotes["Chats"])
    }

    @Test func newPresetsAreNeutral() {
        let texts = [CategoryPresets.neutralChatsTone, CategoryPresets.preset(named: "Work")?.tone ?? "",
                     CategoryPresets.preset(named: "Work")?.customInstructions ?? ""].map { $0.lowercased() }
        for word in ["friends", "lol", "short and casual", "emoji", "brief", "clients"] {
            #expect(!texts.contains { $0.contains(word) }, "\(word)")
        }
    }
}
