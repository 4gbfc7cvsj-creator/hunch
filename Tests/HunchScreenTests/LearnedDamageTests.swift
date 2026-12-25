import Foundation
import HunchCore
import Testing
@testable import HunchScreen

@Suite struct LearnedDamageTests {
    /// Delete All leaves no copy of a file that couldn't be read, even when nothing was loaded from it.
    @Test func clearingAlsoDeletesKeptCopies() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("learned-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func copies() throws -> Int {
            try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.contains(".unreadable-") }.count
        }
        let avatars = dir.appendingPathComponent("avatars.json"), footers = dir.appendingPathComponent("footers.json")
        try Data("[{".utf8).write(to: avatars)
        try Data(#"{"app":[{"unit":5}]}"#.utf8).write(to: footers)
        let a = MyAvatarStore(fileURL: avatars), f = LearnedFooterStore(fileURL: footers)
        #expect(try copies() == 2)
        a.clear()
        f.clear()
        #expect(try copies() == 0)
    }
}
