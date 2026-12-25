import HunchCore
import Testing
@testable import HunchSession

/// When an accepted word counts as lost and is given back (else a second Tab types it twice).
@Suite struct InsertReadBackTests {
    @Test func onlyAPlaceKnownToReportInsertsIsBelieved() {
        var known = InsertReadBack()
        func lost(_ fresh: String?, host: String? = nil) -> Bool {
            known.isLost(app: Fixture.app, urlHost: host, preBefore: "Hello", fresh: fresh)
        }
        #expect(!lost("Hello"))            // may just report late
        known.noteShown(app: Fixture.app, urlHost: nil)
        #expect(lost("Hello"))
        #expect(!lost(nil))                // no answer says nothing
        #expect(!lost("Hello world"))
        #expect(!lost("Hello", host: "example.com"))   // each site on its own
    }

    @Test func aWordAlreadyThereIsNotTheInsertedOne() {
        #expect(!InsertReadBack.shows(" the", before: "in the", preBefore: "in the"))
        #expect(InsertReadBack.shows(" the", before: "in the the", preBefore: "in the"))
        #expect(!InsertReadBack.shows(" world", before: "Hello!", preBefore: "Hello"))
    }
}
