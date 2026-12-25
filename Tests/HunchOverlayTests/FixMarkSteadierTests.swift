import CoreGraphics
import Testing
@testable import HunchOverlay

// The lines under fixed words must not blink while the user types on.

private func rect(_ x: CGFloat) -> CGRect { CGRect(x: x, y: 100, width: 30, height: 16) }

@Test func foundMarksAreDrawnInOrder() {
    var s = FixMarkSteadier()
    let marks = s.place([.init(id: 2, typed: "teh", rect: rect(50)), .init(id: 1, typed: "adn", rect: rect(10))])
    #expect(marks.map(\.id) == [2, 1])
    #expect(marks[0].rect == rect(50))
}

@Test func oneMissKeepsTheLineThenItGoes() {
    var s = FixMarkSteadier()
    _ = s.place([.init(id: 1, typed: "teh", rect: rect(10))])
    #expect(s.place([.init(id: 1, typed: "teh", rect: nil)]) == [FixMark(id: 1, rect: rect(10), typed: "teh")])
    #expect(s.place([.init(id: 1, typed: "teh", rect: nil)]).isEmpty)
}

@Test func aHitResetsTheMissCount() {
    var s = FixMarkSteadier()
    _ = s.place([.init(id: 1, typed: "teh", rect: rect(10))])
    _ = s.place([.init(id: 1, typed: "teh", rect: nil)])
    _ = s.place([.init(id: 1, typed: "teh", rect: rect(12))])
    #expect(s.place([.init(id: 1, typed: "teh", rect: nil)]).map(\.rect) == [rect(12)])
}

@Test func aMissNeverShownDrawsNothing() {
    var s = FixMarkSteadier()
    #expect(s.place([.init(id: 1, typed: "teh", rect: nil)]).isEmpty)
}

@Test func wordsNoLongerFixedGoAtOnce() {
    var s = FixMarkSteadier()
    _ = s.place([.init(id: 1, typed: "teh", rect: rect(10)), .init(id: 2, typed: "adn", rect: rect(50))])
    #expect(s.place([.init(id: 2, typed: "adn", rect: rect(50))]).map(\.id) == [2])
}

@Test func anEditKeepsOnlyTheWordsBeforeIt() {
    var s = FixMarkSteadier()
    _ = s.place([.init(id: 2, typed: "adn", rect: rect(50)), .init(id: 1, typed: "teh", rect: rect(10))])
    #expect(s.keep([1]).map(\.id) == [1])
    #expect(s.shown.map(\.id) == [1])
    s.clear()
    #expect(s.shown.isEmpty)
}

@Test func missesKeepTheLineWhileOnlyTheCaretMoved() {
    var s = FixMarkSteadier()
    _ = s.place([.init(id: 1, typed: "teh", rect: rect(10), isOpen: true)])
    for _ in 0..<4 {
        #expect(s.place([.init(id: 1, typed: "teh", rect: nil, isOpen: true)], textUnchanged: true)
            == [FixMark(id: 1, rect: rect(10), typed: "teh", isOpen: true)])
    }
}
