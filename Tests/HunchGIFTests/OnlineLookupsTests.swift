import Foundation
import Testing
@testable import HunchGIF

@Suite struct OnlineLookupsTests {
    @Test func datamuseRequestCarriesOnlyTheWord() throws {
        let url = try #require(DatamuseClient.url(word: "Happy", antonyms: false))
        #expect(url.absoluteString == "https://api.datamuse.com/words?rel_syn=happy&max=40")
        #expect(DatamuseClient.url(word: "sad", antonyms: true)?.absoluteString.contains("rel_ant=sad") == true)
    }

    @Test func datamuseParse() throws {
        let data = Data(#"[{"word":"glad","score":9},{"word":"Glad","score":8},{"score":1},{"word":"content"}]"#.utf8)
        #expect(try DatamuseClient.parse(data) == ["glad", "content"])
        #expect(try DatamuseClient.parse(Data("[]".utf8)) == [])
        #expect(throws: LookupError.badResponse) { try DatamuseClient.parse(Data("{}".utf8)) }
    }

    @Test func matchCase() {
        #expect(DatamuseClient.matchCase("glad", to: "happy") == "glad")
        #expect(DatamuseClient.matchCase("glad", to: "Happy") == "Glad")
        #expect(DatamuseClient.matchCase("glad", to: "HAPPY") == "GLAD")
    }

    @Test func frankfurterParse() throws {
        let data = Data(#"""
        [{"date":"2026-12-10","base":"EUR","quote":"USD","rate":1.0855},
         {"date":"2026-12-11","base":"EUR","quote":"TWD","rate":35.86},
         {"date":"2026-12-10","base":"EUR","quote":"BAD","rate":0}]
        """#.utf8)
        let parsed = try FrankfurterClient.parse(data)
        #expect(parsed.base == "EUR")
        #expect(parsed.rates == ["USD": 1.0855, "TWD": 35.86])
        #expect(parsed.date == "2026-12-11")
        #expect(throws: LookupError.badResponse) { try FrankfurterClient.parse(Data("[]".utf8)) }
    }
}
