import Testing
@testable import HunchCore

/// Slack, and Discord before its avatar matching knows the writer, show "Name 9:40 AM" sender headers instead
/// of speaker labels (crunch job 117).
@Suite struct ThreadToneListChatTests {
    let slack = "Alex Morgan  9:02 AM\nGood morning, Jamie. The Q4 report is ready for your review.\nJamie Fox  9:40 AM\noh nice ty!! skimmed it, looks solid. can u add a slide on churn tho?"

    @Test func headersStartMessages() {
        let m = ThreadTone.messages(in: slack, writerName: "Alex Morgan")
        #expect(m.count == 2)
        #expect(m[0].mine && !m[1].mine)
        #expect(m[1].text.hasPrefix("oh nice ty!!"))
    }

    @Test func newestIncomingIsFound() {
        #expect(ThreadTone.latestIncoming(in: slack, writerName: "Alex Morgan")?.hasPrefix("oh nice ty!!") == true)
    }

    @Test func toneIsRead() {
        #expect(ThreadTone.of(screen: slack, surface: .chat, writerName: "Alex Morgan") == .formal)
        let casual = "Jordan Lee  10:01 AM\nlol the build broke again 🙃\nAlex Morgan  10:03 AM\nclassic. flaky test again?\nJordan Lee  10:04 AM\nyep wanna pair after lunch"
        #expect(ThreadTone.of(screen: casual, surface: .chat, writerName: "Alex Morgan") == .casual)
    }

    @Test func discordShapesCount() {
        let discord = "v 10:13 AM\nsame\nElle 10:14 AM\nHad it once and I didn't like it.\nYesterday at 4:06 PM\nwho's up"
        let m = ThreadTone.messages(in: discord, writerName: nil)
        #expect(m.map(\.text) == ["same", "Had it once and I didn't like it.", "who's up"])
        #expect(m.allSatisfy { !$0.mine })
    }

    @Test func notHeaders() {
        #expect(ThreadTone.listHeaderName("see you at 10:30 AM") == nil)
        #expect(ThreadTone.listHeaderName("Today 2:14 PM") == nil)
        #expect(ThreadTone.listHeaderName("Saturday 10:37 AM") == nil)
        #expect(ThreadTone.listHeaderName("ok, meet at 5:00") == nil)
        #expect(ThreadTone.listHeaderName("Yesterday at 4:06 PM") == "")
        #expect(ThreadTone.listHeaderName("Jamie Fox  9:40 AM") == "Jamie Fox")
    }

    @Test func labeledScreensKeepTheirLabels() {
        let s = "Them: meet at 10:30 AM?\nMe: sure\nThem: Jordan 10:31 AM"
        #expect(ThreadTone.messages(in: s, writerName: nil).count == 3)
    }

    /// code-review-3 P2-2: a short message ending in a bare time, among headers with AM/PM, is a message.
    @Test func messageEndingInATimeIsNotAHeader() {
        let slack = "Alex Morgan  9:02 AM\nwhen is it?\nJamie Fox  9:40 AM\nLunch 12:30\nsee you there"
        let messages = ThreadTone.messages(in: slack, writerName: nil)
        #expect(messages.count == 2)
        #expect(messages.last?.text == "Lunch 12:30\nsee you there")
    }

    @Test func oneHeaderIsNotAList() {
        #expect(ThreadTone.messages(in: "Jamie Fox 9:40 AM\nhi there", writerName: nil).isEmpty)
    }
}
