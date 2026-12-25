import AppKit
import HunchCore
import Testing
@testable import HunchOverlay

@Suite struct PickListTests {
    @Test func moveWraps() {
        #expect(PickListRules.move(0, count: 3, forward: true) == 1)
        #expect(PickListRules.move(2, count: 3, forward: true) == 0)
        #expect(PickListRules.move(0, count: 3, forward: false) == 2)
        #expect(PickListRules.move(0, count: 0, forward: true) == 0)
    }

    @Test func listNeedsTwoRows() {
        #expect(!PickListRules.showsList(rows: 1))
        #expect(PickListRules.showsList(rows: 2))
    }

    @Test func appsWithTheirOwnList() {
        #expect(PickListRules.appShowsOwnList(bundleID: "com.tinyspeck.slackmacgap", urlHost: nil))
        #expect(PickListRules.appShowsOwnList(bundleID: "com.apple.Safari", urlHost: "app.slack.com"))
        #expect(PickListRules.appShowsOwnList(bundleID: "com.google.Chrome", urlHost: "github.com"))
        #expect(!PickListRules.appShowsOwnList(bundleID: "com.apple.Safari", urlHost: "notgithub.com"))
        #expect(!PickListRules.appShowsOwnList(bundleID: "com.apple.TextEdit", urlHost: nil))
    }
}

@MainActor @Suite struct PickListPanelTests {
    /// The window takes the list's size, first time and after: a list as tall as an earlier window lost
    /// its top rows.
    @Test func windowFitsItsRows() {
        _ = NSApplication.shared
        let list = PickListPanel()
        defer { list.hide() }
        for count in [5, 2, 8] {
            let rows = (0..<count).map { PickRow(icon: "🙂", title: ":row\($0):", detail: "") }
            list.show(rows: rows, selected: 0, topLeft: CGPoint(x: 400, y: 500), caretTop: 520)
            let size = list.makeContent(rows: rows, selected: 0).frame.size
            #expect(abs(list.frameForTesting.height - size.height) <= 1)
            #expect(abs(list.frameForTesting.width - size.width) <= 1)
        }
    }
}

@Suite struct GridMoveTests {
    @Test func gridArrows() {
        #expect(PickListRules.move(0, count: 24, columns: 4, step: .right) == 1)
        #expect(PickListRules.move(3, count: 24, columns: 4, step: .right) == 4)
        #expect(PickListRules.move(23, count: 24, columns: 4, step: .right) == 23)   // stops at the last
        #expect(PickListRules.move(0, count: 24, columns: 4, step: .left) == 0)      // and the first
        #expect(PickListRules.move(1, count: 24, columns: 4, step: .down) == 5)
        #expect(PickListRules.move(5, count: 24, columns: 4, step: .up) == 1)
        #expect(PickListRules.move(1, count: 24, columns: 4, step: .up) == 1)
        // A short last row: Down from a column it doesn't reach stays put.
        #expect(PickListRules.move(3, count: 6, columns: 4, step: .down) == 3)
    }

    /// Pages of two rows: Down on row 2 shows rows 3 and 4; Up on row 3 shows rows 1 and 2.
    @Test func downFromSecondRowTurnsThePage() {
        let next = PickListRules.move(6, count: 24, columns: 4, step: .down)
        #expect(next == 10)
        #expect(PickListRules.page(of: 6, perPage: 8) == 0)
        #expect(PickListRules.page(of: next, perPage: 8) == 1)
        let back = PickListRules.move(next - 4, count: 24, columns: 4, step: .up)
        #expect(PickListRules.page(of: back, perPage: 8) == 0)
        // Right off a page's last GIF goes on to the next page's first.
        #expect(PickListRules.page(of: PickListRules.move(7, count: 24, columns: 4, step: .right), perPage: 8) == 1)
    }
}

@Suite struct GIFGridSizeTests {
    /// Redrawing the grid (each arrow) must keep its size: it once grew a pixel per redraw.
    @MainActor @Test func sizeStaysPutAcrossRedraws() {
        _ = NSApplication.shared
        let panel = GIFGridPanel()
        let images: [NSImage?] = Array(repeating: nil, count: 8)
        var heights: Set<CGFloat> = []
        for selected in 0..<8 {
            panel.show(.results(query: "cats", titles: Array(repeating: "", count: 8), images: images, selected: selected),
                       topLeft: CGPoint(x: 300.4, y: 600.7), caretTop: 618.3)
            heights.insert(panel.frameForTesting.height)
        }
        panel.hide()
        #expect(heights == [GIFGridPanel.size.height])
    }
}
