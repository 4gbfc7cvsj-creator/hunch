import Testing
@testable import HunchCore

// "Undo a fix with": Backspace by default; Double Backspace uses the speed slider.

@Test func undoGestureDefaultsToBackspace() {
    let s = HunchSettings()
    #expect(s.autocorrectUndoGesture == .backspace)
    #expect(s.autocorrectUndoWindowMs == 0)
}

@Test func doubleBackspaceUsesTheSpeedWithinItsRange() {
    var s = HunchSettings()
    s.autocorrectUndoGesture = .doubleBackspace
    s.autocorrectUndoDoubleTapMs = 250
    #expect(s.autocorrectUndoWindowMs == 250)
    s.autocorrectUndoDoubleTapMs = 0  // the old "Single" stop
    #expect(s.autocorrectUndoWindowMs == HunchSettings.undoDoubleTapRange.lowerBound)
    s.autocorrectUndoDoubleTapMs = 5_000
    #expect(s.autocorrectUndoWindowMs == HunchSettings.undoDoubleTapRange.upperBound)
}
