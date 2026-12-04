import CoreGraphics
import Foundation
import Testing
@testable import HunchCore

/// The new-app chip's pure rules: which place it is about, when it shows, the quiet yes, placement.
@Suite struct NewAppChipTests {
    @Test func targetIsAlwaysTheAppAndOnlyAppsGetOne() {
        #expect(NewAppChip.target(bundleID: "com.apple.Safari") == .app(bundleID: "com.apple.Safari"))
        #expect(NewAppChip.offered(for: .app(bundleID: "com.apple.Notes")))
        #expect(!NewAppChip.offered(for: .domain(pattern: "docs.google.com")))
        #expect(!NewAppChip.offered(for: .category(name: "Chats")))
    }

    @Test func showsOnlyWhenPendingWithSomethingToOffer() {
        #expect(NewAppChip.shouldShow(enabled: true, pending: true, suggestionsShown: true, autocorrectShown: false,
                                      otherCardShowing: false))
        #expect(!NewAppChip.shouldShow(enabled: false, pending: true, suggestionsShown: true, autocorrectShown: true,
                                       otherCardShowing: false))
        #expect(!NewAppChip.shouldShow(enabled: true, pending: false, suggestionsShown: true, autocorrectShown: true,
                                       otherCardShowing: false))
        #expect(!NewAppChip.shouldShow(enabled: true, pending: true, suggestionsShown: false, autocorrectShown: false,
                                       otherCardShowing: false))
        #expect(!NewAppChip.shouldShow(enabled: true, pending: true, suggestionsShown: true, autocorrectShown: true,
                                       otherCardShowing: true))
    }

    @Test func threeAcceptsOrThreeKeptFixesAreAQuietYes() {
        var p = NewAppChip.Progress()
        p = p.notingAccepted().notingAccepted()
        #expect(!p.isQuietYes)
        #expect(p.notingAccepted().isQuietYes)
        var f = NewAppChip.Progress()
        f = f.notingFix(1).notingFix(1).notingFix(-1).notingFix(1)  // one undone
        #expect(f.keptFixes == 2 && !f.isQuietYes)
        #expect(f.notingFix(1).isQuietYes)
        // Accepts and fixes don't add up.
        #expect(!NewAppChip.Progress(accepted: 2, keptFixes: 2).isQuietYes)
        // Never below zero.
        #expect(NewAppChip.Progress().notingFix(-1).keptFixes == 0)
    }

    let visible = CGRect(x: 0, y: 0, width: 1440, height: 875)
    let size = CGSize(width: 260, height: 54)

    @Test func sitsAboveTheFieldsTopLeft() {
        let field = CGRect(x: 300, y: 200, width: 600, height: 100)
        let f = NewAppChip.frame(size: size, field: field, window: nil, visible: visible)
        #expect(f.minX == field.minX)
        #expect(f.minY == field.maxY + NewAppChip.gap)
    }

    @Test func belowWhenNoRoomAbove() {
        let field = CGRect(x: 300, y: 600, width: 600, height: 250)
        let f = NewAppChip.frame(size: size, field: field, window: nil, visible: visible)
        #expect(f.maxY == field.minY - NewAppChip.gap)
        #expect(f.minX == field.minX)
    }

    @Test func insideWhenTheFieldFillsTheScreen() {
        let field = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let f = NewAppChip.frame(size: size, field: field, window: nil, visible: visible)
        #expect(visible.contains(f))
        #expect(field.contains(f))
    }

    @Test func windowCornerWithoutAField() {
        let window = CGRect(x: 100, y: 100, width: 900, height: 600)
        let f = NewAppChip.frame(size: size, field: nil, window: window, visible: visible)
        #expect(window.contains(f))
        #expect(f.minX == window.minX + 16)
    }
}
