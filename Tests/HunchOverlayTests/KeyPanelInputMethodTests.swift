import AppKit
import Testing
@testable import HunchOverlay

/// While an input method composes a word, the panels leave its keys alone (review 8, W2).
@MainActor @Suite struct KeyPanelInputMethodTests {
    private func composing() -> NSTextView {
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
        view.setMarkedText("ㄋㄧˇ", selectedRange: NSRange(location: 3, length: 0),
                           replacementRange: NSRange(location: NSNotFound, length: 0))
        return view
    }

    @Test func plainKeysGoToTheInputMethodWhileComposing() {
        let view = composing()
        #expect(view.hasMarkedText())
        #expect(KeyPanel.belongsToInputMethod([], responder: view))
        #expect(KeyPanel.belongsToInputMethod(.shift, responder: view))
        #expect(!KeyPanel.belongsToInputMethod(.command, responder: view))
    }

    @Test func thePanelTakesThemOtherwise() {
        let view = composing()
        view.unmarkText()
        #expect(!KeyPanel.belongsToInputMethod([], responder: view))
        #expect(!KeyPanel.belongsToInputMethod([], responder: nil))
    }

    /// Through the panel itself: Return reaches `onKey` only when nothing is being composed.
    @Test func returnReachesThePanelOnlyWhenNotComposing() throws {
        let panel = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 80),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        let view = composing()
        panel.contentView = view
        #expect(panel.makeFirstResponder(view))
        var taken = 0
        panel.onKey = { _ in taken += 1; return true }
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                windowNumber: panel.windowNumber, context: nil, characters: "\r",
                                                charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        if view.hasMarkedText() { panel.sendEvent(key); #expect(taken == 0) }
        view.unmarkText()
        panel.sendEvent(key)
        #expect(taken == 1)
    }
}
