import AppKit
import Foundation
import HunchCore
import HunchScreen

/// `hunch-eval ax-screen <bundle id> [--watch seconds] [--dump]`: screen context read through
/// Accessibility (`AXChatScreen`) from the app's focused window, as the app would read it, with the
/// time each read takes. `--watch` re-reads on every change signal the app posts for that many
/// seconds. `--dump` prints the window's tree instead. Prints the text: local use only.
func runAXScreenCommand(_ args: [String]) -> Int32 {
    guard let bundleID = args.first, let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
    else { print("usage: hunch-eval ax-screen <running app's bundle id> [--watch seconds] [--dump]"); return 2 }
    let pid = app.processIdentifier
    if args.contains("--dump") {
        // Any app: to see what it shares before a reader exists.
        guard let root = ScreenAXSnapshot.focusedWindow(pid: pid) else { print("no window"); return 1 }
        dump(root, 0)
        return 0
    }
    guard let kind = AXChatScreen.kind(bundleID: bundleID, urlHost: AutoCategories.browserApps.contains(bundleID) ? "tab" : nil, enabled: true) else {
        print("\(bundleID) is read from a screenshot"); return 2
    }
    let senderNames = ChatSides.hasSenderNames(surface: .chat, bundleID: bundleID)

    func readOnce(_ why: String) {
        let t0 = ContinuousClock.now
        guard let root = ScreenAXSnapshot.focusedWindow(pid: pid) else { print("[\(why)] no window"); return }
        let t1 = ContinuousClock.now
        if args.contains("--dump") { dump(root, 0); return }
        let lines = AXChatScreen.lines(kind, root: root)
        let result = lines.flatMap { AXChatScreen.render($0, senderNames: senderNames, maxCharacters: 16_000) }
        let t2 = ContinuousClock.now
        print("[\(why)] snapshot \(t1 - t0), parse \(t2 - t1), lines \(lines.map { String($0.count) } ?? "unreadable")")
        print(result?.text ?? "(nothing)")
        print("---")
    }
    readOnce("first")
    guard let i = args.firstIndex(of: "--watch"), i + 1 < args.count, let seconds = Double(args[i + 1]) else { return 0 }

    var observer: AXObserver?
    let callback: AXObserverCallback = { _, _, name, _ in
        Watch.pending.insert(name as String)
    }
    guard AXObserverCreate(pid, callback, &observer) == .success, let observer else { print("no observer"); return 1 }
    let appElement = AXUIElementCreateApplication(pid)
    for name in [kAXCreatedNotification, kAXValueChangedNotification, kAXUIElementDestroyedNotification,
                 "AXLayoutChanged", "AXLiveRegionChanged", "AXLiveRegionCreated", "AXRowCountChanged",
                 "AXLoadComplete", kAXSelectedChildrenChangedNotification] {
        let r = AXObserverAddNotification(observer, appElement, name as CFString, nil)
        if r != .success { print("cannot watch \(name): \(r.rawValue)") }
    }
    CFRunLoopAddSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(observer), .defaultMode)
    let end = Date().addingTimeInterval(seconds)
    var quietSince: Date?
    while Date() < end {
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        if !Watch.pending.isEmpty {
            quietSince = quietSince ?? Date()
            if Date().timeIntervalSince(quietSince!) >= 0.3 {
                let names = Watch.pending.sorted().joined(separator: ",")
                Watch.pending.removeAll()
                quietSince = nil
                readOnce("changed: \(names)")
            }
        }
    }
    return 0
}

private enum Watch {
    nonisolated(unsafe) static var pending = Set<String>()
}

private func dump(_ n: ScreenAXNode, _ depth: Int) {
    let bits = [n.title, n.label, n.value].filter { !$0.isEmpty }.map { String($0.prefix(120)) }
    print(String(repeating: " ", count: depth) + n.role + (n.subrole.isEmpty ? "" : "/" + n.subrole)
          + (n.focused ? " [focused]" : "") + (bits.isEmpty ? "" : "  " + bits.joined(separator: " | ")))
    n.children.forEach { dump($0, depth + 1) }
}
