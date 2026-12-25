import Foundation
import HunchCore
import Testing
@testable import HunchPolicy

@Suite struct KnownPlacesDamageTests {
    /// A damaged place costs only itself, and what the file held is kept beside it.
    @Test func oneBadPlaceIsLeftOutAndACopyKept() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("places-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("places.json")
        let good = PolicyKey.domain(pattern: "example.com"), gone = PolicyKey.domain(pattern: "example.org")
        let store = KnownPlacesStore(fileURL: url)
        store.add(good)
        store.remove(gone)
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        json["places"] = (json["places"] as? [Any] ?? []) + [["name": 3]]
        let damaged = try JSONSerialization.data(withJSONObject: json)
        try damaged.write(to: url)

        let read = KnownPlacesStore(fileURL: url)
        #expect(read.contains(good))
        #expect(read.origin(of: gone) == .removed)
        let copies = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.contains(".unreadable-") }
        #expect(copies.count == 1)
        read.add(.domain(pattern: "example.net"))
        #expect(try Data(contentsOf: dir.appendingPathComponent(copies[0])) == damaged)
    }
}
