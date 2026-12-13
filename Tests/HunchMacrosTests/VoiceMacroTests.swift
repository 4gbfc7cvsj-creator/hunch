import Foundation
import HunchCore
import Testing
@testable import HunchMacros

/// Thursday 2026-12-03 15:30 UTC, US English.
private let env: MacroEnvironment = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 15, minute: 30))!
    return MacroEnvironment(now: now, calendar: calendar, locale: Locale(identifier: "en_US"))
}()

private let deepseek = PromptModel(name: "DeepSeek", source: .local, command: "deepseek")

private func voice(_ said: String, _ settings: MacroSettings = MacroSettings(),
                   models: [PromptModel] = [deepseek]) -> MacroMatch? {
    VoiceMacro.detect(said, settings: settings, models: models, environment: env)
}

private func result(_ said: String, _ settings: MacroSettings = MacroSettings()) -> String? {
    guard case .insert(let text, _)? = voice(said, settings)?.action else { return nil }
    return text
}

@Suite struct VoiceMacroTests {
    @Test func askAModelByItsName() {
        guard case .ask(let m, let prompt)? = voice("DeepSeek, what's the capital of Peru?")?.action else {
            Issue.record("no ask"); return
        }
        #expect(m.id == deepseek.id)
        #expect(prompt == "what's the capital of Peru?")
        // Heard as two words, or with a colon.
        #expect(voice("Deep Seek: summarize the French revolution")?.kind == .ask)
    }

    @Test func askNeedsAMarkAndAPrompt() {
        // Talking about the model is dictation.
        #expect(voice("DeepSeek released a new model today.") == nil)
        #expect(voice("DeepSeek,") == nil)
        #expect(voice("I asked deepseek, what's up") == nil)
        // The display name isn't a command: talking to a person named like a model stays dictation.
        let claude = PromptModel(name: "Claude", source: .local, command: "cl")
        #expect(voice("Claude, can you send the file", models: [claude]) == nil)
        #expect(voice("cl, summarize this", models: [claude])?.kind == .ask)
        // A later trigger with a result inside the prompt doesn't turn the Ask into something else.
        guard case .ask? = voice("deepseek, what is /5 + 5")?.action else { Issue.record("not an ask"); return }
    }

    @Test func askNeedsTheKindOn() {
        var s = MacroSettings()
        s.setOn(false, for: .ask)
        #expect(voice("deepseek, hello there", s.effective()) == nil)
        #expect(voice("deepseek, hello there", models: []) == nil)
    }

    @Test func math() {
        #expect(result("Calculate 15% of 80.") == "12")
        #expect(result("calculate 15 times 4") == "60")
        #expect(result("compute 100 divided by 8") == "12.5")
        #expect(result("Calculate 2 to the power of 10?") == "1024")
        #expect(result("calculate 10 / 2") == "5")
        #expect(result("計算 3 乘 4") == "12")
    }

    @Test func units() {
        #expect(result("Convert 5 miles to kilometers.") != nil)
        #expect(result("convert 10 kg into pounds") != nil)
    }

    @Test func dates() {
        #expect(result("Date tomorrow.") != nil)
        // The word alone is dictation (a form label, say), not a macro.
        #expect(voice("Date.") == nil)
        #expect(voice("date") == nil)
    }

    @Test func ordinarySentencesStayDictation() {
        #expect(voice("Calculate how much we need for the trip.") == nil)
        #expect(voice("Convert the doc to PDF please.") == nil)
        #expect(voice("Date night was so much fun!") == nil)
        #expect(voice("Calculated risks are fine") == nil)
        #expect(voice("Let's convert 5 miles to km") == nil)
        #expect(voice("calculate 5 + 5\nand more") == nil)
    }

    @Test func offKindsAndMacrosOffDoNothing() {
        var s = MacroSettings()
        s.setOn(false, for: .math)
        #expect(result("calculate 2 + 2", s.effective()) == nil)
        var off = MacroSettings()
        off.enabled = false
        #expect(result("calculate 2 + 2", off) == nil)
    }

    @Test func spokenMathWords() {
        #expect(VoiceMacro.spokenMath("3 plus 4 minus 1") == "3 + 4 - 1")
        #expect(VoiceMacro.spokenMath("5 squared") == "5 ^ 2")
    }
}
