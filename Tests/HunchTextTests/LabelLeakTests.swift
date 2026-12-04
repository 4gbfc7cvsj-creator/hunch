import Testing
import HunchCore
@testable import HunchText

/// A small model copying a lowercase thread starts its reply with "me:", or offers the contact header line
/// ("Riley ›") as the reply (crunch job 99).
@Suite struct LabelLeakTests {
    private let screen = "Riley ›\nMe: can you bring the chairs\nThem: yes, how many?\nThem: and where do they go"

    private func process(_ raw: String, before: String = "", screen: String? = nil) -> PostOutcome {
        var context = PostContext(before: before, after: "", requiredPrefix: "", allowNewlines: false, maxWords: 20,
                                  surface: .chat)
        context.screenText = screen ?? self.screen
        return DefaultPostProcessor(prefaceTexts: []).process(raw, meanLogProb: nil, context: context)
    }

    @Test func lowercaseLeadingLabelIsStripped() {
        #expect(process("me: four should be enough") == .show("four should be enough"))
        #expect(process("them: four should be enough") == .show("four should be enough"))
    }

    @Test func capitalizedLabelStillStripped() {
        #expect(process("Me: four should be enough") == .show("four should be enough"))
    }

    @Test func lowercaseLabelMidTextIsWriting() {
        #expect(process("just tell them: four is plenty") == .show("just tell them: four is plenty"))
    }

    @Test func headerLineIsDropped() {
        #expect(process("Riley ›") == .suppress(.copiesScreen))
    }

    @Test func headerLineCheckNeedsTheScreenLine() {
        #expect(process("Riley ›", screen: "Me: hi\nThem: hey") != .suppress(.copiesScreen))
        #expect(process("four, next to the door") == .show("four, next to the door"))
    }
}

/// Name-labeled chats where the writer's name shows once (crunch job 101).
@Suite struct NameLabelLeakTests {
    private func process(_ raw: String, screen: String) -> PostOutcome {
        var context = PostContext(before: "", after: "", requiredPrefix: "", allowNewlines: false, maxWords: 20,
                                  surface: .chat)
        context.screenText = screen
        return DefaultPostProcessor(prefaceTexts: []).process(raw, meanLogProb: nil, context: context)
    }

    @Test func writerNameSeenOnceIsStripped() {
        let screen = "Jordan Lee: the build broke again\nAlex Morgan: classic. flaky test?\nJordan Lee: yep. pair after lunch?"
        #expect(process("Alex Morgan: after lunch works for me", screen: screen) == .show("after lunch works for me"))
    }

    @Test func twoOneOffLabelsInADocumentAreNotAChat() {
        let screen = "Note: the venue changed\nThe rest of the plan stays the same.\nTip: bring a jacket"
        #expect(process("Note: doors open at six", screen: screen) == .show("Note: doors open at six"))
    }
}

/// Window chrome copied from the screen at an empty field: initials avatar, OCR'd chevron, day-and-time stamps
/// (crunch job 115).
@Suite struct ScreenChromeEchoTests {
    private let screen = "SL\nScott ›\nMe: i'll be there in 15\nThem: ok see you\nToday 2:14 PM\nThem: we're out of oat milk\nOK\n5:00 PM"

    private func process(_ raw: String, before: String = "", screen: String? = nil) -> PostOutcome {
        var context = PostContext(before: before, after: "", requiredPrefix: "", allowNewlines: false, maxWords: 20,
                                  surface: .chat)
        context.screenText = screen ?? self.screen
        return DefaultPostProcessor(prefaceTexts: []).process(raw, meanLogProb: nil, context: context)
    }

    @Test func initialsAvatarIsDropped() {
        #expect(process("SL") == .suppress(.copiesScreen))
    }

    @Test func ocrChevronIsDropped() {
        #expect(process("Morgan )", screen: "Morgan )\nToday 10:27 PM\nThem: you up?") == .suppress(.copiesScreen))
        #expect(process("Morgan >", screen: "Morgan >\nThem: you up?") == .suppress(.copiesScreen))
    }

    @Test func dayTimeStampIsDropped() {
        #expect(process("Today 2:14 PM") == .suppress(.copiesScreen))
        #expect(SpeakerLabel.isHeaderLine("Saturday 10:37 AM", screen: "Them: hi\nSaturday 10:37 AM"))
        #expect(SpeakerLabel.isHeaderLine("Mon, Nov 3 at 9:15 AM", screen: "Mon, Nov 3 at 9:15 AM\nThem: hi"))
    }

    @Test func realRepliesThatMatchAScreenLineStay() {
        // A word people send on their own, a bare time, and capitals far from the header are replies.
        #expect(process("OK") == .show("OK"))
        #expect(process("5:00 PM") == .show("5:00 PM"))
        #expect(!SpeakerLabel.isHeaderLine("ASAP", screen: "Them: hi\nMe: hey\nASAP"))
        #expect(!SpeakerLabel.isHeaderLine("SL", screen: "Them: hi\nMe: hey"))
        #expect(!SpeakerLabel.isHeaderLine("sounds good (see you)", screen: "sounds good (see you)"))
    }

    @Test func slackSenderHeaderIsDropped() {
        let slack = "Alex Morgan  9:02 AM\nThe Q4 report is ready.\nJamie Fox  9:40 AM\ncan u add a slide on churn?"
        #expect(process("Alex Morgan 9:40 AM", screen: slack) == .suppress(.copiesScreen))
        #expect(process("Jamie Fox 9:41 AM", screen: slack) == .suppress(.copiesScreen))
        // A name not heading the screen, or a sentence ending in a time, is a reply.
        #expect(process("Jordan at 9:40 AM", screen: slack) != .suppress(.copiesScreen))
        #expect(process("sure, 9:40 AM", screen: slack) != .suppress(.copiesScreen))
        #expect(process("Lunch 12:30 PM", screen: slack) != .suppress(.copiesScreen))
    }

    /// code-review-3 P2-1, P2-3: a reply shaped like a header, on a screen that isn't a list chat, stays; so do
    /// short capital words people send.
    @Test func headerShapedRepliesStay() {
        #expect(process("Dinner 7:30", screen: "Dinner 7:00 PM\nThem: what time works?") != .suppress(.copiesScreen))
        #expect(process("Standup 10:30", screen: "Standup 10:00 AM\nis it moved?") != .suppress(.copiesScreen))
        for word in ["GG", "JK", "ETA", "PTO", "EOD", "TBD", "SG"] {
            #expect(!SpeakerLabel.isHeaderLine(word, screen: "\(word)\nThem: hi"), "\(word)")
        }
    }

    @Test func onlyAtAnEmptyField() {
        #expect(process("SL", before: "hey ") != .suppress(.copiesScreen))
    }
}
