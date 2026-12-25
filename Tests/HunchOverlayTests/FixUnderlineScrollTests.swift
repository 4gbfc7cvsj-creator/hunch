import AppKit
import Testing
@testable import HunchOverlay

@MainActor @Suite struct FixUnderlineScrollTests {
    private let mark = FixMark(id: 1, rect: CGRect(x: -9000, y: -9000, width: 40, height: 16), typed: "teh")

    /// Lines stay hidden for a whole scroll and are asked for once, after its last event.
    @Test func hiddenUntilTheScrollRests() async throws {
        _ = NSApplication.shared
        let lines = FixUnderlinePresenter()
        var asked = 0
        lines.onScrolled = { asked += 1 }
        lines.show([mark])
        #expect(lines.linesShowing == 1 && lines.isWatching)
        for _ in 0..<5 {
            lines.scrolled()
            #expect(lines.linesShowing == 0 && lines.isWatching && asked == 0)
            // A lookup from before the scroll comes in: not drawn, and the scroll is still followed.
            lines.show([mark])
            #expect(lines.linesShowing == 0 && lines.isWatching)
            lines.show([])
            #expect(lines.isWatching)
        }
        for _ in 0..<200 where asked == 0 { try await Task.sleep(for: .milliseconds(25)) }
        #expect(asked == 1)
        lines.show([mark])
        #expect(lines.linesShowing == 1)
        lines.show([])
        #expect(lines.linesShowing == 0 && !lines.isWatching)
    }

    /// Leaving the field in the middle of a scroll ends it all.
    @Test func hidingEndsTheWait() {
        _ = NSApplication.shared
        let lines = FixUnderlinePresenter()
        lines.show([mark])
        lines.scrolled()
        lines.hide()
        #expect(!lines.isWatching && lines.linesShowing == 0)
    }
}
