import ApplicationServices
import Foundation

/// Reads a window's Accessibility tree for screen context (`AXChatScreen`,
/// docs/features/ax-screen-context.md). A box the user types in is never read: only static text and
/// read-only text areas (Messages' bubbles) carry a value.
public enum ScreenAXSnapshot {
    /// A cap on the walk, for a window with a huge history.
    public static let maxNodes = 25_000
    public static let maxDepth = 90

    /// How long one call may wait for the app. Set on every element (a timeout set on the app element
    /// doesn't carry to the elements read from it); the first call that runs out ends the walk.
    public static let callTimeout: Float = 0.5

    /// The focused window of `pid` as a tree; nil when it can't be read. Blocks while the app answers:
    /// call it off the main thread.
    /// `fieldHash`: the field being typed in (`FieldID.elementHash`, the element's CFHash), marked focused
    /// too: the app's own focused element is sometimes missing (another app in front for a moment).
    public static func focusedWindow(pid: pid_t, fieldHash: Int? = nil) -> ScreenAXNode? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, callTimeout)
        // Chromium and Electron apps build their Accessibility tree only when asked.
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        guard let window = attribute(app, kAXFocusedWindowAttribute), CFGetTypeID(window) == AXUIElementGetTypeID()
        else { return nil }
        let focused = attribute(app, kAXFocusedUIElementAttribute).flatMap {
            CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil  // swiftlint:disable:this force_cast
        }
        let walk = Walk(focused: focused, fieldHash: fieldHash)
        // swiftlint:disable:next force_cast
        return walk.snapshot(window as! AXUIElement, depth: 0)
    }

    private static func attribute(_ element: AXUIElement, _ name: String, walk: Walk? = nil) -> AnyObject? {
        var value: AnyObject?
        let error = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        if error == .cannotComplete { walk?.budget = 0 }  // the app stopped answering in time
        guard error == .success else { return nil }
        return value
    }

    private static func string(_ element: AXUIElement, _ name: String, walk: Walk? = nil) -> String {
        attribute(element, name, walk: walk) as? String ?? ""
    }

    /// One walk of a window: the node budget and how to spot the box being typed in.
    private final class Walk {
        let focused: AXUIElement?
        let fieldHash: Int?
        var budget = maxNodes
        init(focused: AXUIElement?, fieldHash: Int?) {
            self.focused = focused
            self.fieldHash = fieldHash
        }

        func snapshot(_ element: AXUIElement, depth: Int) -> ScreenAXNode {
            ScreenAXSnapshot.snapshot(element, walk: self, depth: depth)
        }
    }

    private static func snapshot(_ element: AXUIElement, walk: Walk, depth: Int) -> ScreenAXNode {
        walk.budget -= 1
        AXUIElementSetMessagingTimeout(element, callTimeout)
        let focused = walk.focused, fieldHash = walk.fieldHash
        func string(_ element: AXUIElement, _ name: String) -> String { Self.string(element, name, walk: walk) }
        let role = string(element, kAXRoleAttribute)
        let textBox = role == "AXTextArea" || role == "AXTextField" || role == "AXComboBox"
        let isFocused = (focused.map { CFEqual($0, element) } ?? false)
            || (textBox && fieldHash == Int(bitPattern: UInt(CFHash(element))))
        var node = ScreenAXNode(role: role, subrole: string(element, kAXSubroleAttribute),
                                title: string(element, kAXTitleAttribute),
                                label: string(element, kAXDescriptionAttribute),
                                domID: string(element, "AXDOMIdentifier"),
                                domClasses: attribute(element, "AXDOMClassList") as? [String] ?? [],
                                focused: isFocused)
        if role == "AXStaticText" {
            node.value = string(element, kAXValueAttribute)
        } else if textBox, !isFocused, !isSettable(element, kAXValueAttribute),
                  string(element, kAXSubroleAttribute) != kAXSecureTextFieldSubrole as String {
            // A read-only text area is shown text (a Messages bubble), not a box someone types in.
            node.value = string(element, kAXValueAttribute)
        }
        guard depth < maxDepth, walk.budget > 0, !textBox, role != "AXMenuBar", role != "AXMenu" else { return node }
        let children = attribute(element, kAXChildrenAttribute, walk: walk) as? [AXUIElement] ?? []
        // Last child first, so a window over the budget loses its oldest parts (a sidebar, the start of
        // a long chat), not the newest messages and the box beside them.
        for child in children.reversed() where walk.budget > 0 {
            node.children.append(snapshot(child, walk: walk, depth: depth + 1))
        }
        node.children.reverse()
        return node
    }

    private static func isSettable(_ element: AXUIElement, _ name: String) -> Bool {
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(element, name as CFString, &settable) == .success else { return true }
        return settable.boolValue
    }
}
