import Foundation
import Testing
@testable import HunchGIF

@Suite struct KlipyClientTests {
    @Test func searchURLCarriesOnlyTheQuery() throws {
        let url = try #require(KlipyClient.searchURL(key: "k1", query: "happy dance", locale: Locale(identifier: "en_US")))
        let parts = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(parts.host == "api.klipy.com")
        #expect(parts.path == "/v2/search")
        let items = Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(items["q"] == "happy dance")
        #expect(items["key"] == "k1")
        #expect(items["limit"] == "24")
        #expect(items["contentfilter"] == "medium")
        #expect(items["locale"] == "en_US")
        #expect(Set(items.keys) == ["key", "q", "limit", "contentfilter", "media_filter", "client_key", "locale", "country"])
    }

    @Test func parsesTenorShape() throws {
        let json = """
        {"results":[
          {"id":"123","title":"Cat","content_description":"Cat falls off table",
           "media_formats":{
             "gif":{"url":"https://static.klipy.com/a/full.gif","dims":[480,270],"size":900000},
             "mediumgif":{"url":"https://static.klipy.com/a/medium.gif","dims":[320,180],"size":300000},
             "tinygif":{"url":"https://static.klipy.com/a/tiny.gif","dims":[220,124],"size":90000}}},
          {"id":"124","media_formats":{
             "gif":{"url":"https://static.klipy.com/b/huge.gif","dims":[1080,1080],"size":12000000},
             "mediumgif":{"url":"https://static.klipy.com/b/medium.gif","dims":[400,400],"size":2000000}}},
          {"id":"ad1","type":"ad","media_formats":{"gif":{"url":"https://ads.example/x.gif"}}},
          {"id":"125","media_formats":{"gif":{"url":"http://insecure.example/x.gif"}}}
        ],"next":"8"}
        """
        let results = try KlipyClient.parse(Data(json.utf8))
        #expect(results.map(\.id) == ["123", "124"])
        #expect(results[0].title == "Cat falls off table")
        #expect(results[0].gifURL.lastPathComponent == "full.gif")
        #expect(results[0].previewURL.lastPathComponent == "tiny.gif")
        #expect(results[0].size == CGSize(width: 480, height: 270))
        // Too big to paste: the medium one, which is also the preview when there's no tiny one.
        #expect(results[1].gifURL.lastPathComponent == "medium.gif")
        #expect(results[1].previewURL.lastPathComponent == "medium.gif")
    }

    @Test func nextPageToken() throws {
        let gif = #"{"id":"1","media_formats":{"gif":{"url":"https://static.klipy.com/a.gif"}}}"#
        #expect(try KlipyClient.parsePage(Data("{\"results\":[\(gif)],\"next\":\"24\"}".utf8)).next == "24")
        #expect(try KlipyClient.parsePage(Data("{\"results\":[\(gif)],\"next\":\"\"}".utf8)).next == nil)
        #expect(try KlipyClient.parsePage(Data("{\"results\":[],\"next\":\"48\"}".utf8)).next == nil)
        let url = try #require(KlipyClient.searchURL(key: "k", query: "cats", pos: "24"))
        #expect(url.query?.contains("pos=24") == true)
        #expect(KlipyClient.searchURL(key: "k", query: "cats")?.query?.contains("pos=") == false)
    }

    @Test func rejectsOtherShapes() {
        #expect(throws: KlipyError.badResponse) { try KlipyClient.parse(Data("[]".utf8)) }
        #expect(throws: KlipyError.badResponse) { try KlipyClient.parse(Data("{\"result\":true}".utf8)) }
        #expect((try? KlipyClient.parse(Data("{\"results\":[]}".utf8))) == [])
    }

    @Test func keyOrder() {
        #expect(GIFKey.resolve(userKey: " mine ", bundled: "built") == "mine")
        #expect(GIFKey.resolve(userKey: "", bundled: "built") == "built")
        #expect(GIFKey.resolve(userKey: nil, bundled: "$(HUNCH_KLIPY_KEY)") == nil)
        #expect(GIFKey.resolve(userKey: nil, bundled: nil) == nil)
    }

    @Test func insertRules() {
        #expect(GIFInsertRules.pastesImage(bundleID: "com.apple.MobileSMS"))
        #expect(!GIFInsertRules.pastesImage(bundleID: "com.apple.TextEdit"))
        #expect(GIFInsertRules.fileName(query: "Happy dance!", id: "ab-12") == "happy-dance-ab12.gif")
        #expect(GIFInsertRules.fileName(query: "!!", id: "") == "gif.gif")
        let entries = GIFInsertRules.pasteboardEntries(fileURL: URL(fileURLWithPath: "/tmp/a.gif"), data: Data([1]))
        #expect(entries.map(\.type) == ["public.file-url", "com.compuserve.gif"])
    }
}
