import AppKit
@preconcurrency import ApplicationServices
import Foundation
import HunchScreen

/// Reads the focused window of a chat app through Accessibility for screen context
/// (docs/features/ax-screen-context.md), off the main thread, and says when the app reports a change.
/// Nothing it reads is kept or logged; a box the user types in is never read.
@MainActor
final class ScreenAXReader {
    /// Change signals come in bursts (a message loading, a reply being written): the read waits this
    /// long after the last one, but never longer than `maxWait` after the first.
    static let settle: Duration = .milliseconds(300)
    static let maxWait: Duration = .seconds(1)

    private let queue = DispatchQueue(label: "hunch.screen.ax", qos: .userInitiated)
    private var watched: (pid: pid_t, observer: AXObserver)?
    private var changeTask: Task<Void, Never>?
    private var firstChange: ContinuousClock.Instant?
    /// Called (on the main actor) once a burst of changes settles.
    var onChange: (() -> Void)?

    /// Signals that the conversation may have changed. Chromium apps (Slack, Claude) post the
    /// layout and live-region ones; Messages posts created / value changed.
    nonisolated static let notifications = [
        kAXCreatedNotification, kAXValueChangedNotification, kAXUIElementDestroyedNotification,
        "AXLayoutChanged", "AXLiveRegionChanged", "AXLiveRegionCreated", "AXRowCountChanged",
        "AXLoadComplete", kAXSelectedChildrenChangedNotification,
    ]

    /// The focused window as a tree; nil when it can't be read.
    func read(pid: pid_t, fieldHash: Int? = nil) async -> ScreenAXNode? {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: ScreenAXSnapshot.focusedWindow(pid: pid, fieldHash: fieldHash))
            }
        }
    }

    /// The app being watched, if any.
    var watchedPID: pid_t? { watched?.pid }

    /// Watches `pid` for changes (one app at a time); nil stops watching.
    func watch(pid: pid_t?) {
        if watched?.pid == pid { return }
        if let (_, observer) = watched {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        watched = nil
        changeTask?.cancel()
        changeTask = nil
        firstChange = nil
        guard let pid else { return }
        var created: AXObserver?
        let callback: AXObserverCallback = { _, element, name, refcon in
            guard let refcon else { return }
            // Typing in the box changes its value on every key: that is not the conversation.
            if (name as String) == kAXValueChangedNotification, ScreenAXReader.isTextBox(element) { return }
            let reader = Unmanaged<ScreenAXReader>.fromOpaque(refcon).takeUnretainedValue()
            MainActor.assumeIsolated { reader.noteChange() }
        }
        guard AXObserverCreate(pid, callback, &created) == .success, let observer = created else { return }
        let app = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for name in Self.notifications {
            AXObserverAddNotification(observer, app, name as CFString, refcon)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        watched = (pid, observer)
    }

    /// A box someone types in (a read-only text area, such as a Messages bubble, is not).
    nonisolated static func isTextBox(_ element: AXUIElement) -> Bool {
        // On the main thread: never wait long for a busy app.
        AXUIElementSetMessagingTimeout(element, 0.1)
        var role: AnyObject?
        guard AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) == .success,
              let role = role as? String,
              role == kAXTextAreaRole || role == kAXTextFieldRole || role == kAXComboBoxRole else { return false }
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success
        else { return true }
        return settable.boolValue
    }

    private func noteChange() {
        let now = ContinuousClock.now
        if firstChange == nil { firstChange = now }
        let wait = min(Self.settle, max(.zero, (firstChange ?? now) + Self.maxWait - now))
        changeTask?.cancel()
        changeTask = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled, let self else { return }
            self.firstChange = nil
            self.changeTask = nil
            self.onChange?()
        }
    }
}
