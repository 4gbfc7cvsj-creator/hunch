import AppKit
import HunchCore
import SwiftUI

/// The list behind the console window: the recorder's entries, newest first, and which one is open.
/// The newest entry stays selected until the user picks an older one; picking the newest again goes
/// back to following it.
@MainActor
@Observable
final class DiagnosticConsoleModel {
    private(set) var entries: [DiagnosticRecord] = []
    private var pickedID: Int?
    private var following = true
    @ObservationIgnored private var token: UInt64?
    /// Record to disk: on while set. Every entry is written to one file next to perf.log.
    private(set) var recording: DiagnosticRecording?
    /// Entries written by the current recording (shown on the button).
    private(set) var recordedCount = 0
    /// Set when the last recording stopped by itself at its size limit (shown under the button).
    private(set) var recordingStopNote: String?
    @ObservationIgnored private var settleTimer: Timer?

    var selected: DiagnosticRecord? {
        if !following, let pickedID, let entry = entries.first(where: { $0.id == pickedID }) { return entry }
        return entries.first
    }

    var isFollowingNewest: Bool { selected?.id == entries.first?.id && following }

    func select(_ id: Int) {
        if id == entries.first?.id {
            following = true
            pickedID = nil
        } else {
            following = false
            pickedID = id
        }
    }

    /// Starts listening to the recorder (the window opened).
    func start() {
        following = true
        pickedID = nil
        token = DiagnosticRecorder.shared.addObserver { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
        refresh()
    }

    /// Starts Record to disk; false when the file couldn't be made.
    @discardableResult
    func startRecording() -> Bool {
        guard recording == nil, let r = try? DiagnosticRecording() else { return recording != nil }
        recording = r
        recordedCount = 0
        recordingStopNote = nil
        r.noteEntries(entries)
        // Entries settle by age too, not only when newer ones arrive.
        settleTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.noteRecording() }
        }
        return true
    }

    /// Stops Record to disk: writes what's left and closes the file.
    func stopRecording() {
        settleTimer?.invalidate()
        settleTimer = nil
        recording?.stop(remaining: DiagnosticRecorder.shared.isEnabled ? DiagnosticRecorder.shared.entries : entries)
        recording = nil
    }

    /// Save to disk: one entry to its own file. Nil when it couldn't be written.
    func save(_ entry: DiagnosticRecord) -> URL? {
        try? DiagnosticLogFiles.save(entry)
    }

    private func noteRecording() {
        guard let recording else { return }
        recording.noteEntries(entries)
        recordedCount = recording.count
        if recording.stoppedAtLimit {
            let name = recording.url.lastPathComponent
            stopRecording()
            recordingStopNote = "Recording stopped at \(DiagnosticRecording.defaultMaxBytes / 1_048_576) MB. It\u{2019}s in \(name)."
        }
    }

    /// Stops listening and drops what was loaded (the window closed). A recording is finished first.
    func stop() {
        stopRecording()
        if let token { DiagnosticRecorder.shared.removeObserver(token) }
        token = nil
        entries = []
        pickedID = nil
        following = true
    }

    private func refresh() {
        entries = DiagnosticRecorder.shared.entries
        noteRecording()
    }
}

/// The diagnostic console window (Settings → Privacy & Data → Diagnostics → Diagnostic console…).
/// Recording runs only while this window is open: opening it switches the recorder on, closing it
/// switches it off and throws everything away. Nothing is saved unless the user saves an entry or
/// records to disk (files next to perf.log, listed under Saved logs).
@MainActor
final class DiagnosticConsoleController: NSObject, NSWindowDelegate {
    static let shared = DiagnosticConsoleController()

    private var window: NSWindow?
    private let model = DiagnosticConsoleModel()

    func show() {
        if window == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 700),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: true)
            window.title = "Hunch Diagnostic Console"
            window.isReleasedWhenClosed = false
            window.minSize = NSSize(width: 760, height: 420)
            window.contentViewController = NSHostingController(rootView: DiagnosticConsoleView(model: model))
            window.delegate = self
            window.center()
            self.window = window
        }
        guard let window else { return }
        if !DiagnosticRecorder.shared.isEnabled {
            DiagnosticRecorder.shared.enable()
            model.start()
        }
        NSApp.activate(ignoringOtherApps: true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    /// The app is quitting: a recording is written out and closed.
    func appWillTerminate() {
        model.stopRecording()
    }

    func windowWillClose(_ notification: Notification) {
        // The recording is written out before the recorder throws its entries away.
        model.stop()
        DiagnosticRecorder.shared.disable()
    }
}
