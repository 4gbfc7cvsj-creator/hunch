import Foundation
import Testing
@testable import HunchText

/// A long field: a read holds only the last 4000 characters before the caret, so a fix that changes the
/// text's length moves where the next read starts.
struct CaretMoveWindowTests {
    private static let window = 4000
    private static let filler = (0..<900).map { "word\($0) " }.joined()

    private func read(_ text: String) -> String { String(text.suffix(Self.window)) }

    @Test(arguments: [("coud", "could"), ("beleiveing", "believing"), ("teh", "the"), ("alot", "a lot of")])
    func aFixBehindTheCaretKeepsItsPlace(typed: String, fixed: String) throws {
        let tail = " meet at "
        let before = read(Self.filler + "We " + typed + tail)
        var history = FixHistory<Int>()
        history.update(field: 1, before: before)
        let id = history.record(field: 1, beforeFix: before, original: typed, replacement: fixed, tail: tail, automatic: true)
        let now = read(Self.filler + "We " + fixed + tail)
        // The line under the word is placed from this: nil took every line down until the next key.
        let home = try #require(history.home)
        #expect(CaretMove.text(home: home, before: now, after: "") == "")
        history.update(field: 1, before: now)
        #expect(history.entries.map(\.id) == [id])
        // Typed on.
        history.update(field: 1, before: read(Self.filler + "We " + fixed + tail + "n"))
        #expect(history.entries.map(\.id) == [id])
        #expect(history.entries.first?.span == fixed + tail + "n")
    }

    @Test func caretMovedBackAfterALongerFix() {
        let home = read(Self.filler + "We coud meet at ").replacingOccurrences(of: "coud", with: "could")
        let all = Self.filler + "We could meet at "
        #expect(CaretMove.text(home: home, before: read(all), after: "") == "")
        #expect(CaretMove.text(home: home, before: read(String(all.dropLast(3))), after: "at ") == "at ")
    }

    @Test func otherTextIsNoMove() {
        let home = read(Self.filler + "We could meet at ")
        #expect(CaretMove.text(home: home, before: read(Self.filler + "We could meet in "), after: "") == nil)
        #expect(CaretMove.text(home: home, before: String(home.dropFirst(5).dropLast(2)), after: "xy") == nil)
    }
}
