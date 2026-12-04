import Foundation
import Testing
@testable import HunchCore

/// The lean prompt for Qwen (crunch job 111): only the conversation's own tone note stays of the tone and notes;
/// About me and writing habits go; screen, place and style stay.
@Suite struct LeanPromptTests {
    let app = AppIdentity(bundleID: "com.example.chat", pid: 7, localizedName: "Chat")
    let field = FieldID(pid: 7, elementHash: 1, generation: 1)

    func input(thread: ThreadTone? = nil, style: SuggestionStyle? = nil) -> PromptInput {
        var policy = AppPolicy()
        policy.tone = "Clear and professional."
        policy.customInstructions = "Clients only."
        var settings = HunchSettings()
        settings.customInstructions = "British spelling."
        settings.usePersonalInfo = true
        settings.aboutMe = "I run a bakery."
        let context = TextContext(app: app, field: field, before: "Sounds good, I", after: "",
                                  metadata: FieldMetadata(surface: .chat), contentSignature: 0)
        let env = RequestEnvironment(screenContext: "Them: lunch tomorrow?", fullUserName: "Alex Morgan",
                                     loginName: "alex", style: style, threadTone: thread)
        return SuggestionRequestBuilder.make(id: RequestID(1), context: context, policy: policy, settings: settings,
                                             environment: env).input
    }

    @Test func keepsOnlyTheThreadNote() {
        var i = input(thread: .casual)
        #expect(i.threadToneNote == ThreadTone.casual.instruction)
        LeanPrompt.apply(&i)
        #expect(i.appInstructions == ThreadTone.casual.instruction)
        #expect(i.aboutWriter == nil)
        #expect(i.globalInstructions == nil)
        #expect(i.screenContext == "Them: lunch tomorrow?")
        #expect(i.appName == "Chat")
    }

    @Test func noThreadMeansNoToneNote() {
        var i = input()
        LeanPrompt.apply(&i)
        #expect(i.appInstructions == nil)
    }

    @Test func pickedStyleStays() {
        let formal = SuggestionStyle.builtIn(id: "formal")!
        var i = input(thread: .casual, style: formal)
        LeanPrompt.apply(&i)
        #expect(i.appInstructions == nil)
        #expect(i.styleInstructions == formal.instructions)
    }

    @Test func onlyQwenWithTheSwitch() {
        #expect(LeanPrompt.applies(to: .qwen, switchOn: true))
        #expect(!LeanPrompt.applies(to: .gemma, switchOn: true))
        #expect(!LeanPrompt.applies(to: .qwen, switchOn: false))
    }
}
