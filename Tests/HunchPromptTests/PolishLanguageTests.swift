import HunchCore
import Testing
@testable import HunchPrompt

@Suite struct PolishLanguageTests {
    private func code(_ text: String) -> String? { PolishLanguage.detect(text)?.code }

    @Test func detectsTheLanguageOfTheText() {
        #expect(code("我們今天開會討論了新合約，大家都同意下個月開始執行") == "zh-Hant")
        #expect(code("我们今天开会讨论了新合同，大家都同意下个月开始执行") == "zh-Hans")
        #expect(code("昨日の会議の資料を送ります、確認してもらえますか") == "ja")
        #expect(code("내일 회의에 참석할 수 없을 것 같아요") == "ko")
        #expect(code("bonjour, je vous ecrit pour confirmer notre rendez vous de mardi") == "fr")
        #expect(code("sorry im gonna be late today like 20 min, u guys can start without me") == "en")
    }

    @Test func mixedTextGoesByMostOfIt() {
        #expect(code("我們下禮拜要 release 新的 feature，請大家記得先 review 我的 code") == "zh-Hant")
        #expect(code("can u bring the 茶葉蛋 tomorrow, everyone loved it last time") == "en")
    }

    @Test func unclearTextNamesNoLanguage() {
        #expect(code("") == nil)
        #expect(code("ok") == nil)
        #expect(code("1234 $50") == nil)
        // Rough English is never named as another language.
        for text in ["thx see u tmrw", "np lgtm ship it", "pls fix asap, cc sam n jo", "idk tbh, prob nah",
                     "hey jordan r we still on 4 thurs", "omw, b there in 5 min or so", "can u snd me teh docs plz",
                     "ur msg dint go thru, resend pls", "gonna grab lunch w sam brb"] {
            #expect(code(text) == nil || code(text) == "en", "\(text) read as \(code(text) ?? "")")
        }
    }

    private func prompt(_ source: String, languages: [String], shape: WriteShape = .paragraph,
                        refinements: [String] = []) -> String {
        let request = WriteRequest(id: RequestID(1), mode: .polish, source: source, shape: shape,
                                   refinements: refinements, previousDraft: refinements.isEmpty ? nil : "草稿",
                                   context: PromptInput(before: "", preferredLanguages: languages))
        return WriteForMeFramer().frame(request, profile: gemmaInstruct, budget: 4096, counter: ScalarCounter())
            .segments.map(\.text).joined()
    }

    @Test func promptNamesTheTextsLanguageNotTheKeyboards() {
        for shape in [WriteShape.paragraph, .aiPrompt] {
            let t = prompt("我們明天開會討論新合約", languages: ["en-US"], shape: shape)
            #expect(t.contains(WriteForMeFramer.languages + "Traditional Chinese."))
            #expect(t.contains(WriteForMeFramer.polishHeader(in: "Traditional Chinese", shape: shape) + "我們明天開會討論新合約"))
            #expect(!t.contains("I write in: English"))
        }
    }

    @Test func englishPromptStaysAsItWas() {
        let source = "the report have some mistakes and we should fix them before the meeting"
        let t = prompt(source, languages: ["en-US"])
        #expect(t.contains(WriteForMeFramer.languages + "English (United States)."))
        #expect(t.contains(WriteForMeFramer.polishHeader + source))
        // A Chinese keyboard doesn't make English text Chinese.
        #expect(prompt(source, languages: ["zh-Hant-US"]).contains(WriteForMeFramer.languages + "English."))
    }

    @Test func unclearTextGetsNoLanguageLine() {
        #expect(!prompt("ok", languages: ["en-US"]).contains(WriteForMeFramer.languages))
    }

    @Test func aRefinementThatNamesALanguageDecides() {
        let source = "我們明天開會討論新合約"
        #expect(!prompt(source, languages: ["en-US"], refinements: ["now in English"]).contains("do not translate"))
        #expect(prompt(source, languages: ["en-US"], refinements: ["shorter"]).contains("do not translate"))
    }
}
