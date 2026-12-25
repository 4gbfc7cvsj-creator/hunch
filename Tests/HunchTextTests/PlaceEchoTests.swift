import Testing
import HunchCore
@testable import HunchText

/// A completion that continues the prompt's own place line ("I am typing in Google Chrome (mail.google.com).")
/// instead of the writer's text is dropped (crunch job 84).
@Suite struct PlaceEchoTests {
    private func process(_ raw: String, before: String, place: String?) -> PostOutcome {
        var context = PostContext(before: before, after: "", requiredPrefix: "", allowNewlines: false, maxWords: 20,
                                  surface: .email)
        context.placeText = place
        return DefaultPostProcessor(prefaceTexts: []).process(raw, meanLogProb: nil,
                                                                                         context: context)
    }

    @Test func placeLineEchoIsDropped() {
        let out = process("am typing in Google Chrome (mail.google.com).", before: "I ",
                          place: "Google Chrome (mail.google.com)")
        #expect(out == .suppress(.metaReply))
    }

    @Test func ordinaryReplyPasses() {
        let out = process("will send the slides by Friday.", before: "I ", place: "Google Chrome (mail.google.com)")
        #expect(out != .suppress(.metaReply))
    }

    @Test func cutShortOrOneWordPlacesAreCaught() {
        #expect(process("am typing in Google", before: "I ", place: "Google Chrome (mail.google.com)")
                == .suppress(.metaReply))
        #expect(process("am typing in Slack.", before: "I ", place: "Slack") == .suppress(.metaReply))
    }

    @Test func mentioningTheAppAloneIsFine() {
        #expect(process("will post it in Slack later", before: "I ", place: "Slack") != .suppress(.metaReply))
        #expect(process("am typing in a hurry, sorry", before: "I ", place: "Slack") != .suppress(.metaReply))
    }

    @Test func typedTextAlreadyNamingThePlaceIsFine() {
        let out = process("mail.google.com and check the inbox", before: "Open mail.google.com, then go back to ",
                          place: "Google Chrome (mail.google.com)")
        #expect(out != .suppress(.metaReply))
    }
}

/// The thread tone note echoed into a suggestion (crunch job 92).
@Suite struct ToneNoteEchoTests {
    private func process(_ raw: String, before: String) -> PostOutcome {
        let context = PostContext(before: before, after: "", requiredPrefix: "", allowNewlines: false, maxWords: 20,
                                  surface: .chat)
        return DefaultPostProcessor(prefaceTexts: []).process(raw, meanLogProb: nil, context: context)
    }

    @Test func noteEchoIsDropped() {
        #expect(process("conversation is formal: write", before: "The ") == .suppress(.metaReply))
        #expect(process("form others will read it as a record", before: "This is a ") == .suppress(.metaReply))
    }

    @Test func ordinaryPhrasesPass() {
        #expect(process("way I write emails has changed", before: "The ") != .suppress(.metaReply))
        #expect(process("answer in complete sentences, please", before: "Can you ") != .suppress(.metaReply))
    }
}
