import ApplicationServices
import Testing
@testable import HunchFocus

/// Stands in for a page: elements are told apart by a made-up pid, nothing is asked of a real app.
private struct FakePage: CaretElementReading {
    static var button: AXUIElement { AXUIElementCreateApplication(990_001) }
    static var text: AXUIElement { AXUIElementCreateApplication(990_002) }
    static var box: AXUIElement { AXUIElementCreateApplication(990_003) }

    var focusedRole: String? = "AXButton"
    var focusedIsEditable = false
    var hasCaret = true
    var caretIsInBox = true
    var boxHasFocus: Bool? = true
    var sawTimeout = false

    func string(_ element: AXUIElement, _ name: String) -> String? {
        CFEqual(element, Self.button) && name == AXName.role ? focusedRole : nil
    }
    func bool(_ element: AXUIElement, _ name: String) -> Bool? {
        CFEqual(element, Self.box) && name == AXName.focused ? boxHasFocus : nil
    }
    func isSettable(_ element: AXUIElement, _ name: String) -> Bool { focusedIsEditable }
    func element(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        CFEqual(element, Self.text) && name == AXName.editableAncestor && caretIsInBox ? Self.box : nil
    }
    func elementAtCaret(_ element: AXUIElement) -> AXUIElement? { hasCaret ? Self.text : nil }
}

@Suite struct HiddenTextBoxTests {
    private func found(_ page: FakePage) -> AXUIElement? { HiddenTextBox.behind(FakePage.button, client: page) }

    @Test(arguments: ["AXButton", "AXGroup", "AXWebArea"])
    func boxInsideAButtonIsFound(role: String) {
        #expect(found(FakePage(focusedRole: role)).map { CFEqual($0, FakePage.box) } == true)
    }

    @Test(arguments: ["AXTextArea", "AXTextField", "AXComboBox", "AXSearchField"])
    func aReportedTextBoxIsKept(role: String) {
        #expect(found(FakePage(focusedRole: role)) == nil)
    }

    @Test func anEditablePageIsKept() { #expect(found(FakePage(focusedIsEditable: true)) == nil) }

    @Test func aClickInPlainPageTextIsNotABox() { #expect(found(FakePage(caretIsInBox: false)) == nil) }

    @Test func aCaretLeftBehindInABoxWithoutFocusDoesNotCount() {
        #expect(found(FakePage(boxHasFocus: false)) == nil)
        #expect(found(FakePage(boxHasFocus: nil)) == nil)
    }

    @Test func appsWithoutTextMarkersAreLeftAlone() { #expect(found(FakePage(hasCaret: false)) == nil) }
}
