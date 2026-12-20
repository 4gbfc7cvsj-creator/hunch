import Foundation
import Testing
@testable import HunchGIF

/// Edge cases of the synonym (Datamuse) and exchange rate (Frankfurter) clients not covered in
/// `OnlineLookupsTests`.
@Suite struct OnlineLookupsMoreTests {
    @Test func datamuseEncodesSeveralWordsAndTakesALimit() {
        #expect(DatamuseClient.url(word: "Ice Cream", antonyms: false, limit: 5)?.absoluteString
                == "https://api.datamuse.com/words?rel_syn=ice%20cream&max=5")
    }

    @Test func datamuseTrimsAndSkipsBadEntries() throws {
        let data = Data(#"[{"word":" glad "},{"word":"   "},{"word":7},{"word":"GLAD"},{"word":"cheerful"}]"#.utf8)
        #expect(try DatamuseClient.parse(data) == ["glad", "cheerful"])
    }

    @Test func datamuseRejectsOtherShapes() {
        #expect(throws: LookupError.badResponse) { try DatamuseClient.parse(Data("not json".utf8)) }
        #expect(throws: LookupError.badResponse) { try DatamuseClient.parse(Data("[1,2]".utf8)) }
    }

    @Test func matchCaseEdges() {
        #expect(DatamuseClient.matchCase("glad", to: "H") == "Glad")        // one capital isn't all caps
        #expect(DatamuseClient.matchCase("glad", to: "hAPPY") == "glad")    // goes by the first letter
        #expect(DatamuseClient.matchCase("glad", to: "Happy!") == "Glad")
        #expect(DatamuseClient.matchCase("glad", to: "HAPPY-GO") == "GLAD")
        #expect(DatamuseClient.matchCase("ice cream", to: "Happy") == "Ice cream")
        #expect(DatamuseClient.matchCase("glad", to: "123") == "glad")
        #expect(DatamuseClient.matchCase("開心", to: "快樂") == "開心")      // no case to match
    }

    @Test func frankfurterRequestSendsNothingOfTheUser() {
        #expect(FrankfurterClient.url.host == "api.frankfurter.dev")
        #expect(FrankfurterClient.url.query == "base=EUR")
    }

    @Test func frankfurterUppercasesAndSkipsBadRates() throws {
        let data = Data(#"""
        [{"base":"eur","quote":"usd","rate":1.1},
         {"quote":"JPY","rate":"155"},
         {"quote":"GBP","rate":-1},
         {"rate":2}]
        """#.utf8)
        let parsed = try FrankfurterClient.parse(data)
        #expect(parsed.base == "EUR")
        #expect(parsed.rates == ["USD": 1.1])
        #expect(parsed.date == "")
    }

    @Test func frankfurterRejectsOtherShapes() {
        #expect(throws: LookupError.badResponse) { try FrankfurterClient.parse(Data("{}".utf8)) }
        #expect(throws: LookupError.badResponse) {
            try FrankfurterClient.parse(Data(#"[{"quote":"USD","rate":0}]"#.utf8))
        }
    }
}
