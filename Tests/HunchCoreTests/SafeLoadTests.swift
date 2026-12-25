import Foundation
import Testing
@testable import HunchCore

@Suite struct SafeLoadTests {
    private struct Item: Codable, Equatable { var n: Int }

    private func file(_ text: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("SafeLoad-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("items.json")
        try Data(text.utf8).write(to: url)
        return url
    }

    @Test func aGoodFileLeavesNoCopy() throws {
        let url = try file(#"[{"n":1},{"n":2}]"#)
        #expect(SafeLoad.json(LenientArray<Item>.self, at: url)?.values == [Item(n: 1), Item(n: 2)])
        #expect(SafeLoad.copies(of: url).isEmpty)
    }

    @Test func aBadRecordCostsOnlyItselfAndACopyIsKeptOnce() throws {
        let text = #"{"a":[{"n":1},{"n":"x"},null,{"n":3}],"b":7}"#
        let url = try file(text)
        for _ in 0..<2 {
            let read = SafeLoad.json(LenientDictionary<LenientArray<Item>>.self, at: url)?.values.mapValues(\.values)
            #expect(read == ["a": [Item(n: 1), Item(n: 3)]])
        }
        let copies = SafeLoad.copies(of: url)
        #expect(copies.count == 1)
        #expect(try Data(contentsOf: copies[0]) == Data(text.utf8))
        let mode = try FileManager.default.attributesOfItem(atPath: copies[0].path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        try SafeLoad.removeCopies(of: url)
        #expect(SafeLoad.copies(of: url).isEmpty)
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test func aFileThatIsNotJSONIsCopied() throws {
        let url = try file("[{")
        #expect(SafeLoad.json(LenientArray<Item>.self, at: url) == nil)
        #expect(SafeLoad.copies(of: url).count == 1)
    }

    @Test func aMissingFileIsNothing() {
        #expect(SafeLoad.json(LenientArray<Item>.self, at: URL(fileURLWithPath: "/nonexistent/x.json")) == nil)
    }
}
