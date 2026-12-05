import Foundation
import Testing
@testable import HunchCore

@Suite struct MacroSettingsDecodingTests {
    private func decode(_ json: String) throws -> MacroSettings {
        try JSONDecoder().decode(MacroSettings.self, from: Data(json.utf8))
    }

    @Test func emptyTriggerFromAnOldFileTurnsTheKindOff() throws {
        let s = try decode(#"{"triggers":{"math":"","units":">"}}"#)
        #expect(!s.isOn(.math))
        #expect(s.trigger(for: .math) == "/")
        #expect(s.isOn(.units))
        #expect(s.trigger(for: .units) == ">")
    }

    @Test func unusableTriggerFallsBackToTheDefaultAndKeepsTheKindOn() throws {
        let s = try decode(#"{"triggers":{"math":":","dates":"ab","units":"-"}}"#)
        for kind in [MacroKind.math, .dates, .units] {
            #expect(s.isOn(kind))
            #expect(s.trigger(for: kind) == "/")
        }
    }

    @Test func clashingSymbolsAreNotTriggers() {
        for bad in [":", "-", "+", "*", ".", "(", "%", "a", "5", " ", "", "//"] {
            #expect(!MacroSettings.isUsableTrigger(bad), "\(bad)")
        }
        for good in ["/", "=", ">", ";", "!", "#", "~"] {
            #expect(MacroSettings.isUsableTrigger(good), "\(good)")
        }
    }

    @Test func missingKeysGiveDefaults() throws {
        let s = try decode("{}")
        #expect(s.enabled && s.triggers.isEmpty && s.commands == ModelMacro.builtIns)
    }
}

@Suite struct PromptModelMigrationTests {
    private func decode(_ json: String) throws -> PromptModel {
        try JSONDecoder().decode(PromptModel.self, from: Data(json.utf8))
    }
    private let id = "00000000-0000-0000-0000-000000000001"

    @Test func oldModelWithoutPrefixNeverTriggers() throws {
        let m = try decode(#"{"id":"\#(id)","name":"Claude","prefix":"","source":{"local":{}}}"#)
        #expect(m.command == "")
        let none = try decode(#"{"id":"\#(id)","name":"Claude","source":{"local":{}}}"#)
        #expect(none.command == "")
    }

    @Test func oldModelWithPrefixGetsItsNameAsMacroName() throws {
        let m = try decode(#"{"id":"\#(id)","name":"Claude 4","prefix":"$\\","source":{"local":{}}}"#)
        #expect(m.command == "claude4")
    }

    @Test func savedCommandIsKept() throws {
        let m = try decode(#"{"id":"\#(id)","name":"Claude","prefix":"","command":"cl","source":{"local":{}}}"#)
        #expect(m.command == "cl")
    }

    @Test func duplicateNamesAreNumbered() {
        let models = ["claude", "Claude", "", "claude", "other"].map { PromptModel(name: $0, source: .local, command: $0) }
        let out = PromptModel.uniquingCommands(models).map(\.command)
        #expect(out == ["claude", "Claude2", "", "claude3", "other"])
    }

    @Test func aNumberThatWouldBeTooLongLeavesTheNameEmpty() {
        let long = String(repeating: "a", count: 24)
        let out = PromptModel.uniquingCommands([long, long].map { PromptModel(name: $0, source: .local, command: $0) })
        #expect(out.map(\.command) == [long, ""])
    }
}

@Suite struct MacroNameClashTests {
    private func settings(snippets: [String] = [], commands: [String] = [],
                          triggers: [String: String] = [:]) -> MacroSettings {
        MacroSettings(triggers: triggers, snippets: snippets.map { MacroSnippet(name: $0, text: "x") },
                      commands: commands.map { ModelMacro(name: $0, label: $0, instruction: "i") })
    }
    private func ask(_ names: [String]) -> [PromptModel] {
        names.map { PromptModel(name: $0, source: .local, command: $0) }
    }

    @Test func namesOnATriggerCoverEveryKindUsingIt() {
        let s = settings(snippets: ["sig"], commands: ["fix"], triggers: ["commands": ">"])
        #expect(MacroNames.names(on: "/", in: s, asks: ask(["claude"])).sorted() == ["claude", "sig"])
        #expect(MacroNames.names(on: ">", in: s, asks: []) == ["fix"])
    }

    @Test func theItemBeingEditedIsLeftOut() {
        let snippet = MacroSnippet(name: "sig", text: "x")
        var s = settings()
        s.snippets = [snippet]
        #expect(MacroNames.names(on: "/", in: s, asks: [], exceptID: snippet.id).isEmpty)
    }

    @Test func commandNameTakenBySnippetOnTheSameTrigger() {
        let s = settings(snippets: ["fix"], commands: [])
        let taken = MacroNames.names(on: "/", in: s, asks: [])
        #expect(MacroNames.problem("fix", taken: taken) != nil)
    }

    @Test func clashesAreFoundOnlyOnOneTrigger() {
        let same = settings(snippets: ["fix", "sig"], commands: ["Fix"])
        #expect(MacroNames.clashes(in: same, asks: ask(["sig"])) == ["fix", "sig"])
        let apart = settings(snippets: ["fix"], commands: ["fix"], triggers: ["commands": ">"])
        #expect(MacroNames.clashes(in: apart, asks: []).isEmpty)
        #expect(MacroNames.clashNote([]) == nil)
        #expect(MacroNames.clashNote(["fix"])?.contains("fix") == true)
    }

    @Test func aKindThatIsOffDoesNotClash() {
        var s = settings(snippets: ["fix"], commands: ["fix"])
        s.setOn(false, for: .commands)
        #expect(MacroNames.clashes(in: s, asks: []).isEmpty)
    }

    @Test func restoreSkipsABuiltInWhoseNameIsTaken() {
        let builtIns = ModelMacro.builtIns
        let fix = builtIns[0]
        // The user deleted the built-in "fix" and made their own with that name.
        let own = ModelMacro(name: fix.name, label: "Mine", instruction: "i")
        let rest = builtIns.filter { $0.id != fix.id }
        let restored = MacroNames.restorableBuiltIns(existing: [own] + rest, builtIns: builtIns)
        #expect(restored.isEmpty)
        // Nothing taken: it comes back.
        #expect(MacroNames.restorableBuiltIns(existing: rest, builtIns: builtIns).map(\.id) == [fix.id])
    }
}
