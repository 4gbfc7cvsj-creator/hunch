import Foundation
import Testing
@testable import HunchCore

@Suite struct DrawDebugLogStripTests {
    @Test func stripImagesAreDeletedAndLogsKept() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for name in DrawDebugLog.stripImageNames + ["draw.log"] {
            try Data([1]).write(to: dir.appendingPathComponent(name))
        }
        DrawDebugLog.deleteStripImages(in: dir)
        let left = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(left == ["draw.log"])
    }
}
