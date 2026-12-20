import AppKit
@preconcurrency import ApplicationServices
import Foundation
import HunchCore
import HunchScreen

/// Reads a chat app's window through Accessibility, off the main thread (a large chat takes ~150 ms),
/// for the EXPERIMENTAL voice conversation mode. Nothing it reads is kept or logged.
final class ChatWindowReader: @unchecked Sendable {
    private let app: AXUIElement
    private let queue = DispatchQueue(label: "hunch.conversation.ax", qos: .userInitiated)
    /// The part of the window holding the conversation: the nearest ancestor of the text box the
    /// mode started in that holds messages. A window can show two chats side by side (Claude's
    /// split view), and only the one being answered is read. Touched only on `queue`.
    private var container: AXUIElement?
    /// The text box the conversation started in.
    private var box: AXUIElement?
    /// Ancestors looked at when finding `container`.
    static let maxClimb = 40
    /// A cap on the walk, for a window with a huge history.
    static let maxNodes = 25_000
    static let maxDepth = 90

    /// `fieldHash`: the text box Hunch saw focused (`FieldID.elementHash`), for when the app doesn't
    /// report its focused element (Claude sometimes doesn't; then both panes of a split view were read).
    /// `manual`: ask Chromium and Electron apps to build their Accessibility tree (voice conversation
    /// reads the chat); dictation only measures the focused box, which the field reader already reached.
    /// Messages and Slack: read with screen context's reader for the app (`AXChatScreen`), falling back
    /// to message articles when it finds no conversation.
    private let screenKind: AXChatScreen.Kind?
    private let pid: pid_t
    private let fieldHash: Int?

    init(pid: pid_t, bundleID: String? = nil, fieldHash: Int? = nil, manual: Bool = true) {
        self.pid = pid
        self.fieldHash = fieldHash
        screenKind = bundleID.flatMap { AXChatScreen.kind(bundleID: $0, enabled: true) }
            .flatMap { AXChatScreen.readsVoiceConversation($0) ? $0 : nil }
        app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        // Chromium and Electron apps build their Accessibility tree only when asked.
        if manual { AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue) }
        let focused = Self.attribute(app, kAXFocusedUIElementAttribute).map { $0 as! AXUIElement }
        if let focused, Self.isTextBox(focused) {
            box = focused
        } else if let fieldHash, let window = Self.attribute(app, kAXFocusedWindowAttribute) {
            var budget = Self.maxNodes
            box = Self.find(in: window as! AXUIElement, depth: 0, budget: &budget) {
                Self.isTextBox($0) && Int(bitPattern: UInt(CFHash($0))) == fieldHash
            } ?? focused
        } else {
            box = focused
        }
    }

    private static func isTextBox(_ element: AXUIElement) -> Bool {
        ["AXTextArea", "AXTextField", "AXComboBox"].contains(string(element, kAXRoleAttribute))
    }

    private static func find(in element: AXUIElement, depth: Int, budget: inout Int,
                             where match: (AXUIElement) -> Bool) -> AXUIElement? {
        budget -= 1
        if match(element) { return element }
        guard depth < maxDepth, budget > 0 else { return nil }
        for child in attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] where budget > 0 {
            if let hit = find(in: child, depth: depth + 1, budget: &budget, where: match) { return hit }
        }
        return nil
    }

    /// The frame of the chat box the user sees, in Accessibility coordinates (top-left origin, points);
    /// nil when unknown. The text area itself is often only part of it (Claude's sits between the +
    /// button and the mic buttons), so this looks a few ancestors up for the card around it.
    func boxFrame() async -> CGRect? {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                guard let box, let inner = Self.frame(of: box) else { return continuation.resume(returning: nil) }
                // Among the near ancestors no more than a little taller than the text area, the
                // widest is the card; of equally wide ones the shortest (a taller one adds rows below
                // the box, such as Claude's model picker, and put the line under it).
                var best = inner
                var element = box
                for _ in 0..<8 {
                    guard let parent = Self.attribute(element, kAXParentAttribute) else { break }
                    element = parent as! AXUIElement
                    guard let frame = Self.frame(of: element) else { continue }
                    if frame.height > inner.height + Self.boxSlack { break }
                    guard frame.width >= inner.width, frame.minX <= inner.minX + 1, frame.maxX >= inner.maxX - 1 else { continue }
                    // A box adds buttons beside its text, not a whole toolbar or window row.
                    if frame.width > inner.width + Self.boxSideSlack { break }
                    if frame.width > best.width + 0.5 || (abs(frame.width - best.width) <= 0.5 && frame.height < best.height
                                                           && frame.height >= inner.height) {
                        best = frame
                    }
                }
                continuation.resume(returning: best)
            }
        }
    }

    /// How much taller than the text area the chat box may be (its button row, padding).
    static let boxSlack: CGFloat = 80
    /// How much wider (its buttons beside the text).
    static let boxSideSlack: CGFloat = 160

    private static func frame(of element: AXUIElement) -> CGRect? {
        var point = CGPoint.zero
        var size = CGSize.zero
        guard let p = attribute(element, kAXPositionAttribute), let z = attribute(element, kAXSizeAttribute),
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(z) == AXValueGetTypeID(),
              AXValueGetValue(p as! AXValue, .cgPoint, &point), AXValueGetValue(z as! AXValue, .cgSize, &size),
              size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: point, size: size)
    }

    struct Read: Sendable {
        var messages: [ChatMessage]
        var responding: Bool
    }

    /// The focused window's messages; nil when the window can't be read.
    func read(sent: [String]) async -> Read? {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                // Messages and Slack draw no message articles: their own reader, as for screen context.
                if let screenKind, let root = ScreenAXSnapshot.focusedWindow(pid: pid, fieldHash: fieldHash),
                   let lines = AXChatScreen.lines(screenKind, root: root, sent: sent) {
                    continuation.resume(returning: Read(messages: AXChatScreen.chatMessages(lines), responding: false))
                    return
                }
                // The conversation's own pane, while it is still there.
                if let container {
                    var budget = Self.maxNodes
                    let root = Self.snapshot(container, depth: 0, budget: &budget)
                    let messages = ChatTranscript.messages(in: root, sent: sent)
                    if !messages.isEmpty {
                        continuation.resume(returning: Read(messages: messages,
                                                            responding: ChatTranscript.isResponding(root)))
                        return
                    }
                    self.container = nil
                }
                // Find it again: the text box's ancestors, nearest first, up to its window (cheap: one
                // call each). Then one snapshot of the window, noting where each ancestor sits in it,
                // and the nearest ancestor holding messages is the pane. (Snapshotting each ancestor
                // in turn cost a whole window per level on every poll while the pane was empty.)
                var chain: [AXUIElement] = []
                var element = box ?? Self.attribute(app, kAXFocusedUIElementAttribute).map { $0 as! AXUIElement }
                while let current = element, chain.count < Self.maxClimb {
                    guard let parent = Self.attribute(current, kAXParentAttribute) else { break }
                    let up = parent as! AXUIElement
                    let role = Self.string(up, kAXRoleAttribute)
                    if role == "AXApplication" { break }
                    chain.append(up)
                    if role == "AXWindow" { break }
                    element = up
                }
                let top = chain.last.flatMap { Self.string($0, kAXRoleAttribute) == "AXWindow" ? $0 : nil }
                    ?? Self.attribute(app, kAXFocusedWindowAttribute).map { $0 as! AXUIElement }
                guard let top else {
                    continuation.resume(returning: nil)
                    return
                }
                var budget = Self.maxNodes
                var found: [Int: ChatAXNode] = [:]
                let root = Self.snapshot(top, depth: 0, budget: &budget, marking: chain, found: &found)
                for index in chain.indices {
                    guard let node = found[index] else { continue }
                    let messages = ChatTranscript.messages(in: node, sent: sent)
                    if !messages.isEmpty {
                        self.container = chain[index]
                        continuation.resume(returning: Read(messages: messages,
                                                            responding: ChatTranscript.isResponding(node)))
                        return
                    }
                }
                // No messages near the box (an empty chat): the whole window, not cached.
                continuation.resume(returning: Read(messages: ChatTranscript.messages(in: root, sent: sent),
                                                    responding: ChatTranscript.isResponding(root)))
            }
        }
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private static func string(_ element: AXUIElement, _ name: String) -> String {
        attribute(element, name) as? String ?? ""
    }

    private static func snapshot(_ element: AXUIElement, depth: Int, budget: inout Int) -> ChatAXNode {
        var none: [Int: ChatAXNode] = [:]
        return snapshot(element, depth: depth, budget: &budget, marking: [], found: &none)
    }

    /// Same, also keeping the node of each element in `marking` (by its index there) in `found`.
    private static func snapshot(_ element: AXUIElement, depth: Int, budget: inout Int, marking: [AXUIElement],
                                 found: inout [Int: ChatAXNode]) -> ChatAXNode {
        budget -= 1
        let role = string(element, kAXRoleAttribute)
        var node = ChatAXNode(role: role, subrole: string(element, kAXSubroleAttribute),
                              title: string(element, kAXTitleAttribute), label: string(element, kAXDescriptionAttribute),
                              domID: string(element, "AXDOMIdentifier"),
                              domClasses: attribute(element, "AXDOMClassList") as? [String] ?? [])
        // Only text needs its value; a text box's value is the user's draft and stays unread.
        if role == "AXStaticText" { node.value = string(element, kAXValueAttribute) }
        guard depth < maxDepth, budget > 0, role != "AXTextArea", role != "AXTextField" else { return node }
        let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
        for child in children where budget > 0 {
            node.children.append(snapshot(child, depth: depth + 1, budget: &budget, marking: marking, found: &found))
        }
        if let index = marking.firstIndex(where: { CFEqual($0, element) }) { found[index] = node }
        return node
    }
}
