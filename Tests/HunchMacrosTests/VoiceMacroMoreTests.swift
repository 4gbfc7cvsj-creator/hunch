import Foundation
import HunchCore
import Testing
@testable import HunchMacros

/// Edge cases of voice macros not covered in `VoiceMacroTests`.

/// Thursday 2026-12-03 15:30 UTC, US English.
private let env: MacroEnvironment = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 15, minute: 30))!
    return MacroEnvironment(now: now, calendar: calendar, locale: Locale(identifier: "en_US"))
}()

private let deepseek = PromptModel(name: "DeepSeek", source: .local, command: "deepseek")

private func voice(_ said: String, _ settings: MacroSettings = MacroSettings(),
                   models: [PromptModel] = [deepseek], rates: CurrencyRates? = nil) -> MacroMatch? {
    var environment = env
    environment.currencyRates = rates
    return VoiceMacro.detect(said, settings: settings, models: models, environment: environment)
}

private func result(_ said: String, _ settings: MacroSettings = MacroSettings(),
                    rates: CurrencyRates? = nil) -> String? {
    guard case .insert(let text, _)? = voice(said, settings, rates: rates)?.action else { return nil }
    return text
}

@Suite struct VoiceMacroMoreTests {
    @Test func askTypedIsWhatTheUserWouldType() {
        #expect(voice("DeepSeek, hi there")?.typed == "/deepseek hi there")
        var own = MacroSettings()
        own.setTrigger("~", for: .ask)
        #expect(voice("DeepSeek, hi there", own)?.typed == "~deepseek hi there")
    }

    @Test func askHeardWithAHyphen() {
        guard case .ask(_, let prompt)? = voice("Deep-Seek, hi there")?.action else {
            Issue.record("no ask"); return
        }
        #expect(prompt == "hi there")
    }

    @Test func askPromptLength() {
        let limit = DirectPromptTrigger.maxPromptCharacters
        #expect(voice("deepseek, " + String(repeating: "a", count: limit))?.kind == .ask)
        #expect(voice("deepseek, " + String(repeating: "a", count: limit + 1)) == nil)
    }

    @Test func aShorterCommandDoesntTakeALongerOne() {
        let deep = PromptModel(name: "Deep", source: .local, command: "deep")
        guard case .ask(let m, _)? = voice("deepseek, hello", models: [deep, deepseek])?.action else {
            Issue.record("no ask"); return
        }
        #expect(m.id == deepseek.id)
    }

    @Test func modelWithoutACommandIsSkipped() {
        let blank = PromptModel(name: "Blank", source: .local, command: "")
        #expect(voice("Blank, hello there", models: [blank]) == nil)
    }

    @Test func chineseKeywordsWithoutSpacesAndFullWidthMarks() {
        #expect(result("計算3乘4") == "12")
        #expect(result("計算，3 加 4") == "7")
        #expect(result("计算 10 除以 4") == "2.5")
        #expect(result("计算 10 减 4") == "6")
        #expect(result("日期 tomorrow") != nil)
    }

    @Test func englishKeywordNeedsASpaceOrMark() {
        #expect(voice("calculate5 + 5") == nil)
        #expect(result("Calculate: 5 + 5") == "10")
        #expect(voice("calculate .") == nil)
    }

    @Test func endMarksAndOuterSpacesAreDropped() {
        #expect(result("calculate 3 plus 4?!") == "7")
        #expect(result("  calculate 2 plus 2  ") == "4")
        #expect(voice("   ") == nil)
    }

    @Test func mathTypedUsesTheMathTrigger() {
        #expect(voice("calculate 2 plus 2")?.typed == "/2 + 2")
        var own = MacroSettings()
        own.setTrigger("~", for: .math)
        #expect(result("calculate 2 plus 2", own) == "4")
        #expect(voice("calculate 2 plus 2", own)?.typed == "~2 + 2")
    }

    @Test func currencyOnlyWithConsentAndRates() {
        let rates = CurrencyRates(base: "EUR", rates: ["USD": 1.0, "TWD": 32.15], date: "2026-12-10",
                                  fetchedAt: Date(timeIntervalSince1970: 0))
        // Not asked yet, or no rates yet: dictation, not a question in the middle of speech.
        #expect(voice("convert 100 usd to twd", rates: rates) == nil)
        var allowed = MacroSettings()
        allowed.currencyAllowed = true
        #expect(voice("convert 100 usd to twd", allowed) == nil)
        #expect(result("Convert 100 USD into TWD.", allowed, rates: rates) == "NT$3,215")
    }

    @Test func unitsOffLeavesConvertAsDictation() {
        var s = MacroSettings()
        s.setOn(false, for: .units)
        #expect(voice("convert 5 miles to km", s.effective()) == nil)
    }

    @Test func moreSpokenMath() {
        #expect(VoiceMacro.spokenMath("2 multiplied by 3") == "2 * 3")
        #expect(VoiceMacro.spokenMath("2 cubed") == "2 ^ 3")
        #expect(VoiceMacro.spokenMath("20 percent of 50") == "20 % of 50")
        #expect(VoiceMacro.spokenMath("10 MINUS 4") == "10 - 4")
        #expect(VoiceMacro.spokenMath("surplus 3") == "surplus 3")   // only whole words
        #expect(VoiceMacro.spokenMath("3除以4") == "3 / 4")
        #expect(VoiceMacro.spokenMath("3乘以4") == "3 * 4")
    }

    @Test func spokenUnitsAndEndMarks() {
        #expect(VoiceMacro.spokenUnits("5 miles into km") == "5 miles to km")
        #expect(VoiceMacro.spokenUnits("into the wild") == "into the wild")
        #expect(VoiceMacro.trimEnd("5 + 5 。") == "5 + 5")
        #expect(VoiceMacro.trimEnd("...") == "")
    }

    @Test func afterTheKeyword() {
        #expect(VoiceMacro.after("deepseek", in: "Deep Seek: hi", needsMark: true) == " hi")
        #expect(VoiceMacro.after("deepseek", in: "deepseek hi", needsMark: true) == nil)
        #expect(VoiceMacro.after("calculate", in: "calculate 5", needsMark: false) == " 5")
        #expect(VoiceMacro.after("calculate", in: "calculate", needsMark: false) == nil)
        #expect(VoiceMacro.after("計算", in: "計算3", needsMark: false) == "3")
    }

    @Test func cjkScalars() {
        for s in ["日", "カ", "한"] { #expect(VoiceScript.isCJK(s.unicodeScalars.first!)) }
        for s in ["a", "é", "😀"] { #expect(!VoiceScript.isCJK(s.unicodeScalars.first!)) }
    }
}
