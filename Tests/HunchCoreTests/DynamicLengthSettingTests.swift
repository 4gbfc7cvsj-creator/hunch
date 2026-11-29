import Foundation
import Testing
@testable import HunchCore

/// Dynamic length in the app: the request builder applies `DynamicLength.app` when the app's or
/// General's switch is on, with the room the coordinator measured.
@Suite struct DynamicLengthSettingTests {
    let app = AppIdentity(bundleID: "com.example.notes", pid: 7, localizedName: "Notes")
    let field = FieldID(pid: 7, elementHash: 1, generation: 1)

    func request(policy: AppPolicy = AppPolicy(), settings: HunchSettings = HunchSettings(), room: Int? = nil,
                 style: SuggestionStyle? = nil) -> CompletionRequest {
        let context = TextContext(app: app, field: field, before: "Thanks for the notes, I", after: "",
                                  metadata: FieldMetadata(surface: .note), contentSignature: 0)
        return SuggestionRequestBuilder.make(id: RequestID(1), context: context, policy: policy, settings: settings,
                                             environment: RequestEnvironment(style: style, roomCharacters: room))
    }

    @Test func offByDefault() {
        #expect(HunchSettings().dynamicLength == false)
        let r = request()
        #expect(r.decode.dynamicLength == nil)
        #expect(r.decode.maxWords == LengthPreset.medium.maxWords)
    }

    @Test func generalSwitchAppliesTheAppPreset() {
        var s = HunchSettings()
        s.dynamicLength = true
        let d = request(settings: s, room: 40).decode
        #expect(d.dynamicLength?.startWords == 7)
        #expect(d.dynamicLength?.threshold == -0.9)
        #expect(d.dynamicLength?.ceiling == 15)
        #expect(d.dynamicLength?.ceilingChars == 40)
        #expect(d.maxWords == 15 && d.minWords == 1)
        #expect(!d.stopAtSentenceEnd && !d.holdEndBelowMinWords)
    }

    @Test func noRoomMeansOnlyTheWordCap() {
        var s = HunchSettings()
        s.dynamicLength = true
        #expect(request(settings: s).decode.dynamicLength?.ceilingChars == nil)
        #expect(request(settings: s, room: 0).decode.dynamicLength?.ceilingChars == 1)
    }

    @Test func appChoiceWinsOverGeneral() {
        var s = HunchSettings()
        s.dynamicLength = true
        var fixed = AppPolicy()
        fixed.dynamicLength = false
        fixed.length = .long
        #expect(request(policy: fixed, settings: s).decode.dynamicLength == nil)
        var dynamic = AppPolicy()
        dynamic.dynamicLength = true
        #expect(request(policy: dynamic).decode.dynamicLength != nil)
    }

    @Test func dynamicReplacesAStylesLength() {
        var s = HunchSettings()
        s.dynamicLength = true
        let style = SuggestionStyle(name: "Brief", instructions: "Short.", length: .short)
        #expect(request(settings: s, style: style).decode.dynamicLength != nil)
        #expect(request(style: style).decode.maxWords == LengthPreset.short.maxWords)
    }

    @Test func oldPatchesDecodeWithoutIt() throws {
        let p = try JSONDecoder().decode(AppPolicyPatch.self, from: Data(#"{"length": "long"}"#.utf8))
        #expect(p.dynamicLength == nil && p.length == .long)
    }

    @Test func consoleTextNamesTheEdge() {
        let t = DynamicLengthTrace(startWords: 7, threshold: -0.9, ceiling: 15, roomCharacters: 38, generatedWords: 9,
                                   generatedMean: -0.4, stop: .room)
        let text = DiagnosticSections.dynamicStopText(t)
        #expect(text.contains("9 words"))
        #expect(text.contains("right edge"))
        #expect(text.contains("38 characters"))
        let items = DiagnosticSections.dynamicLength(t).items
        #expect(items.contains { $0.label == "Room on the caret line" && $0.text.contains("38") })
    }

    @Test func consoleTextNamesTheCapConfidenceAndCutBack() {
        var t = DynamicLengthTrace(startWords: 7, threshold: -0.9, ceiling: 15, roomCharacters: nil, generatedWords: 15,
                                   generatedMean: -0.3, stop: .wordBudget)
        #expect(DiagnosticSections.dynamicStopText(t).contains("15-word cap"))
        t.stop = .confidenceStop
        #expect(DiagnosticSections.dynamicStopText(t).contains("below the threshold"))
        t.stop = .endOfGeneration
        t.generatedWords = 7
        t.cutBackTo = 3
        t.keptMean = -0.7
        #expect(DiagnosticSections.dynamicStopText(t).contains("cut the suggestion back to 3 words"))
        #expect(DiagnosticSections.dynamicLength(t).items.contains { $0.label == "Cut back" })
        #expect(DiagnosticSections.dynamicLength(t).items.contains { $0.text.contains("only estimated") })
    }

    @Test func cutBackMarkInTheWordView() {
        let tokens = [" one", " two", " three", " four"].map { DiagnosticToken(byteCount: $0.utf8.count, logProb: -1) }
        let t = DynamicLengthTrace(startWords: 4, threshold: -0.5, ceiling: 15, roomCharacters: nil, generatedWords: 4,
                                   generatedMean: -1.15, stop: .endOfGeneration, cutBackTo: 2, keptMean: -0.3)
        let out = DiagnosticWords.output(generated: " one two three four", tokens: tokens, trim: nil, postCuts: [],
                                         shown: " one two", stopText: nil, meanLogProb: -0.3, dynamic: t)
        #expect(out.cuts.count == 1)
        #expect(out.cuts.first?.afterWords == 2)
        if case .dynamicCutBack(let from, let to, _, _, _)? = out.cuts.first?.reason {
            #expect(from == 4 && to == 2)
        } else { Issue.record("expected a dynamic cut back") }
        #expect(out.cuts.first?.reason.text.contains("cut back from 4 to 2 words") == true)
    }
}
