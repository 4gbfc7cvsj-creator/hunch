import CoreGraphics
import Testing
@testable import HunchOverlay

struct FixBubbleLayoutTests {
    @Test func weakerWordsAreLeftOutFirst() {
        #expect(FixBubbleLayout.fit(widths: [60, 60, 60], trailing: 30, maxWidth: 400) == (3, false))
        #expect(FixBubbleLayout.fit(widths: [60, 60, 60, 60], trailing: 30, maxWidth: 400) == (3, false))
        #expect(FixBubbleLayout.fit(widths: [200, 150, 20], trailing: 30, maxWidth: 380) == (2, false))
        #expect(FixBubbleLayout.fit(widths: [], trailing: 30, maxWidth: 380) == (0, false))
    }

    @Test func oneWordAlwaysStaysAndWrapsWhenTooWide() {
        #expect(FixBubbleLayout.fit(widths: [500, 20], trailing: 30, maxWidth: 380) == (1, true))
    }

    private let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)

    @Test func aboveTheWordOrBelowWithoutRoom() {
        let size = CGSize(width: 200, height: 30)
        #expect(FixBubbleLayout.origin(size: size, word: CGRect(x: 100, y: 400, width: 40, height: 16), visible: screen)
            == CGPoint(x: 94, y: 421))
        #expect(FixBubbleLayout.origin(size: size, word: CGRect(x: 100, y: 780, width: 40, height: 16), visible: screen).y == 745)
    }

    @Test func staysOnTheScreen() {
        let size = CGSize(width: 200, height: 30)
        #expect(FixBubbleLayout.origin(size: size, word: CGRect(x: 950, y: 400, width: 40, height: 16), visible: screen).x == 796)
        #expect(FixBubbleLayout.origin(size: size, word: CGRect(x: 0, y: 400, width: 40, height: 16), visible: screen).x == 4)
    }
}
