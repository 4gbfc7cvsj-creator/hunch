import Testing
@testable import HunchOverlay

@Suite struct PickListTests {
    @Test func moveWraps() {
        #expect(PickListRules.move(0, count: 3, forward: true) == 1)
        #expect(PickListRules.move(2, count: 3, forward: true) == 0)
        #expect(PickListRules.move(0, count: 3, forward: false) == 2)
        #expect(PickListRules.move(0, count: 0, forward: true) == 0)
    }

    @Test func listNeedsTwoRows() {
        #expect(!PickListRules.showsList(rows: 1))
        #expect(PickListRules.showsList(rows: 2))
    }

    @Test func appsWithTheirOwnList() {
        #expect(PickListRules.appShowsOwnList(bundleID: "com.tinyspeck.slackmacgap", urlHost: nil))
        #expect(PickListRules.appShowsOwnList(bundleID: "com.apple.Safari", urlHost: "app.slack.com"))
        #expect(PickListRules.appShowsOwnList(bundleID: "com.google.Chrome", urlHost: "github.com"))
        #expect(!PickListRules.appShowsOwnList(bundleID: "com.apple.Safari", urlHost: "notgithub.com"))
        #expect(!PickListRules.appShowsOwnList(bundleID: "com.apple.TextEdit", urlHost: nil))
    }
}
