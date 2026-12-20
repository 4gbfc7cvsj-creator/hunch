import Foundation
import Testing
@testable import HunchGIF

/// Edge cases of the KLIPY request, response parsing and paste rules not covered in `KlipyClientTests`.
@Suite struct KlipyClientMoreTests {
    private func items(_ url: URL?) throws -> [String: String] {
        let url = try #require(url)
        let parts = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        return Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    }

    @Test func searchURLLocaleAndCountry() throws {
        let tw = try items(KlipyClient.searchURL(key: "k", query: "貓", locale: Locale(identifier: "zh_TW")))
        #expect(tw["locale"] == "zh_TW")
        #expect(tw["country"] == "TW")
        #expect(tw["q"] == "貓")
    }

    @Test func searchURLKeepsTheQueryWhole() throws {
        // "&" and "=" in the search stay inside `q`, not new parameters.
        let found = try items(KlipyClient.searchURL(key: "k", query: "cats & dogs=love", locale: Locale(identifier: "en_US")))
        #expect(found["q"] == "cats & dogs=love")
        #expect(found["dogs"] == nil)
    }

    @Test func searchURLLimitAndEmptyPos() throws {
        let found = try items(KlipyClient.searchURL(key: "k", query: "cats", pos: "", locale: Locale(identifier: "en_US"),
                                                    limit: 8))
        #expect(found["limit"] == "8")
        #expect(found["pos"] == nil)
        #expect(found["media_filter"] == "gif,mediumgif,tinygif")
        #expect(found["client_key"] == "hunch")
    }

    @Test func numericAndZeroNextTokens() throws {
        let gif = #"{"id":"1","media_formats":{"gif":{"url":"https://static.klipy.com/a.gif"}}}"#
        #expect(try KlipyClient.parsePage(Data("{\"results\":[\(gif)],\"next\":48}".utf8)).next == "48")
        #expect(try KlipyClient.parsePage(Data("{\"results\":[\(gif)],\"next\":\"0\"}".utf8)).next == nil)
        #expect(try KlipyClient.parsePage(Data("{\"results\":[\(gif)]}".utf8)).next == nil)
    }

    @Test func idAndTitleFallbacks() throws {
        let json = """
        {"results":[
          {"id":7,"title":"Cat","content_description":"",
           "media_formats":{"gif":{"url":"https://s.example/a.gif","size":1000}}},
          {"media_formats":{"gif":{"url":"https://s.example/b.gif","size":1000}}}
        ]}
        """
        let results = try KlipyClient.parse(Data(json.utf8))
        #expect(results.count == 2)
        #expect(results[0].id == "7")
        #expect(results[0].title == "Cat")   // an empty description falls back to the title
        #expect(results[1].id == "https://s.example/b.gif")   // no id: the GIF's URL
        #expect(results[1].title == "")
    }

    @Test func skipsAdsInAnyCaseAndItemsWithoutMedia() throws {
        let json = """
        {"results":[
          {"id":"ad","type":"AD","media_formats":{"gif":{"url":"https://ads.example/x.gif"}}},
          {"id":"none"},
          {"id":"ok","type":"gif","media_formats":{"gif":{"url":"https://s.example/ok.gif"}}}
        ]}
        """
        #expect(try KlipyClient.parse(Data(json.utf8)).map(\.id) == ["ok"])
    }

    @Test func tinyOnlyIsBothPreviewAndPaste() throws {
        let json = #"{"results":[{"id":"1","media_formats":{"tinygif":{"url":"https://s.example/t.gif"}}}]}"#
        let r = try #require(try KlipyClient.parse(Data(json.utf8)).first)
        #expect(r.gifURL.lastPathComponent == "t.gif")
        #expect(r.previewURL.lastPathComponent == "t.gif")
    }

    @Test func pasteLimitBoundary() throws {
        func picked(fullBytes: Int) throws -> String {
            let json = """
            {"results":[{"id":"1","media_formats":{
              "gif":{"url":"https://s.example/f.gif","size":\(fullBytes)},
              "mediumgif":{"url":"https://s.example/m.gif","size":1000}}}]}
            """
            return try #require(try KlipyClient.parse(Data(json.utf8)).first).gifURL.lastPathComponent
        }
        #expect(try picked(fullBytes: KlipyClient.maxPasteBytes) == "f.gif")
        #expect(try picked(fullBytes: KlipyClient.maxPasteBytes + 1) == "m.gif")
    }

    @Test func oversizedFullAloneIsStillOffered() throws {
        // Nothing smaller to fall back on: the full GIF, and the download cap decides.
        let json = #"{"results":[{"id":"1","media_formats":{"gif":{"url":"https://s.example/f.gif","size":9000000}}}]}"#
        let r = try #require(try KlipyClient.parse(Data(json.utf8)).first)
        #expect(r.gifURL.lastPathComponent == "f.gif")
    }

    @Test func insecureMediumIsIgnored() throws {
        let json = """
        {"results":[{"id":"1","media_formats":{
          "gif":{"url":"https://s.example/f.gif","size":9000000},
          "mediumgif":{"url":"http://s.example/m.gif","size":1000},
          "tinygif":{"url":"https://s.example/t.gif","size":1000}}}]}
        """
        let r = try #require(try KlipyClient.parse(Data(json.utf8)).first)
        #expect(r.gifURL.lastPathComponent == "t.gif")
    }

    @Test func badDimsGiveNoSize() throws {
        let json = #"{"results":[{"id":"1","media_formats":{"gif":{"url":"https://s.example/f.gif","dims":[480]}}}]}"#
        let r = try #require(try KlipyClient.parse(Data(json.utf8)).first)
        #expect(r.size == nil)
    }

    @Test func searchWithoutAKeyFailsBeforeAnyRequest() async {
        await #expect(throws: KlipyError.noKey) {
            _ = try await KlipyClient.search(key: "", query: "cats")
        }
    }

    @Test func downloadRefusesPlainHTTP() async {
        await #expect(throws: KlipyError.badResponse) {
            _ = try await KlipyClient.download(URL(string: "http://static.klipy.com/a.gif")!)
        }
    }

    @Test func keyTrimsBothSources() {
        #expect(GIFKey.resolve(userKey: "   ", bundled: " built\n") == "built")
        #expect(GIFKey.resolve(userKey: "\tmine", bundled: nil) == "mine")
    }

    @Test func fileNameKeepsFourWordsAndTwelveIDCharacters() {
        #expect(GIFInsertRules.fileName(query: "Cat Falls Off The Table Again", id: "abcdefghijklmnop")
                == "cat-falls-off-the-abcdefghijkl.gif")
        #expect(GIFInsertRules.fileName(query: "", id: "x1") == "gif-x1.gif")
    }

    @Test func pasteboardEntriesCarryTheFileAndItsBytes() {
        let file = URL(fileURLWithPath: "/tmp/a.gif")
        let entries = GIFInsertRules.pasteboardEntries(fileURL: file, data: Data([1, 2, 3]))
        #expect(entries[0].data == Data(file.absoluteString.utf8))
        #expect(entries[1].data == Data([1, 2, 3]))
    }

    @Test func imageAppsAreExactBundleIDs() {
        #expect(GIFInsertRules.pastesImage(bundleID: "com.tinyspeck.slackmacgap"))
        #expect(!GIFInsertRules.pastesImage(bundleID: "com.apple.mobilesms"))   // case matters
        #expect(!GIFInsertRules.pastesImage(bundleID: ""))
    }
}
