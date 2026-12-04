import ApplicationServices
import AppKit
import AVFoundation
import CoreGraphics
import HunchCore
import Observation
import SwiftUI

/// Live status of the system permissions Hunch uses.
@MainActor
@Observable
final class PermissionsModel {
    enum Kind: CaseIterable {
        case accessibility, inputMonitoring, screenRecording, microphone

        /// Asked for during the welcome tour (the microphone again on its Dictation page, and on first
        /// dictation).
        static let tourKinds: [Kind] = [.accessibility, .inputMonitoring, .screenRecording, .microphone]

        var title: String {
            switch self {
            case .accessibility: "Accessibility"
            case .inputMonitoring: "Input Monitoring"
            case .screenRecording: "Screen Recording"
            case .microphone: "Microphone"
            }
        }

        var caption: String {
            switch self {
            case .accessibility: "Read the text you're typing and where the cursor is"
            case .inputMonitoring: "See Tab and other keys to accept suggestions"
            case .screenRecording: "Optional: read text near the cursor (Screen awareness)"
            case .microphone: "Optional: hear you while you dictate (Dictation)"
            }
        }

        var settingsURL: URL {
            let pane = switch self {
            case .accessibility: "Privacy_Accessibility"
            case .inputMonitoring: "Privacy_ListenEvent"
            case .screenRecording: "Privacy_ScreenCapture"
            case .microphone: "Privacy_Microphone"
            }
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!
        }
    }

    private(set) var granted: [Kind: Bool] = [:]
    /// Kinds where a request was made and the permission is still missing (the system may not
    /// prompt again, so the deep link is offered).
    private(set) var requested: Set<Kind> = []
    private var timer: Timer?

    init() { refresh() }

    func refresh() {
        let next: [Kind: Bool] = [
            .accessibility: AXIsProcessTrusted(),
            .inputMonitoring: CGPreflightListenEventAccess(),
            .screenRecording: CGPreflightScreenCaptureAccess(),
            .microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
        ]
        if next != granted { granted = next }
    }

    func isGranted(_ kind: Kind) -> Bool { granted[kind] ?? false }

    func request(_ kind: Kind) {
        switch kind {
        case .accessibility:
            // Value of kAXTrustedCheckOptionPrompt; the global itself is not concurrency-safe in Swift 6.
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        case .inputMonitoring:
            _ = CGRequestListenEventAccess()
        case .screenRecording:
            _ = CGRequestScreenCaptureAccess()
        case .microphone:
            AVCaptureDevice.requestAccess(for: .audio) { _ in
                Task { @MainActor in self.refresh() }
            }
        }
        requested.insert(kind)
        refresh()
    }

    func openSystemSettings(_ kind: Kind) { NSWorkspace.shared.open(kind.settingsURL) }

    func startPolling() {
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func stopPolling() {
        timer?.invalidate()
        timer = nil
    }
}

extension PermissionsModel {
    /// One short paragraph per permission, worded from the current permission and settings state.
    /// "What Hunch can see" for each permission, following whether it is granted and the settings.
    nonisolated static func privacyItems(granted: [Kind: Bool], settings: HunchSettings) -> [PrivacySummary.Item] {
        var out: [PrivacySummary.Item] = []
        if granted[.accessibility] ?? false {
            var text = "The text around the cursor, the field\u{2019}s position and font, and the app or site name. "
                + "Read when needed and kept in memory only. Secret-looking text (API keys, tokens, passwords) is "
                + "removed from the surrounding text before it\u{2019}s used."
            if settings.learning.enabled {
                text += " Because learning is on, words you use and sentences you typed are saved encrypted on "
                    + "this Mac; see \(SettingsLinks.md("Personalization", "personalization.learnWords"))."
            }
            out.append(.init("Text near your cursor (Accessibility)", text))
        } else {
            out.append(.init("Text near your cursor (Accessibility)",
                             "Not allowed: Hunch can\u{2019}t read text, so it makes no suggestions."))
        }
        out.append(.init("Key presses (Input Monitoring)", granted[.inputMonitoring] ?? false
            ? "Only to know when you\u{2019}re typing and to catch Tab and your shortcuts. Keys aren\u{2019}t recorded."
            : "Not allowed: Hunch can\u{2019}t see Tab or your shortcuts, so suggestions can\u{2019}t be accepted."))
        let screen: String
        if granted[.screenRecording] ?? false {
            screen = settings.screenContextEnabled
                ? "Only the window you\u{2019}re typing in, never other apps, notifications or menus. The text near "
                    + "the cursor is read on this Mac and the image is thrown away at once; a short passage is kept in "
                    + "memory for the current field. A small strip of your typed text is also measured to match the "
                    + "suggestion\u{2019}s size."
                : "Allowed, but Screen Awareness is off: only a small strip of your typed text is measured to match "
                    + "the suggestion\u{2019}s size, then thrown away."
        } else {
            screen = "Not allowed: Hunch doesn\u{2019}t capture the screen, and sizes suggestions from what the app reports."
        }
        out.append(.init("Screen (Screen Recording)", screen))
        return out
    }
}

struct PermissionsSection: View {
    let settings: SettingsModel
    @State private var model = PermissionsModel()

    var body: some View {
        Section {
            ForEach(PermissionsModel.Kind.allCases, id: \.self) { kind in
                row(kind)
            }
        } header: {
            Text("Permissions").searchAnchor("privacy.permissions")
        }
        .onAppear { model.startPolling() }
        .onDisappear { model.stopPolling() }
    }

    private func row(_ kind: PermissionsModel.Kind) -> some View {
        let granted = model.isGranted(kind)
        return HStack(spacing: 8) {
            Circle()
                .fill(granted ? Color.green : Color.red)
                .frame(width: 8, height: 8)
                .accessibilityLabel(granted ? "Granted" : "Not granted")
            VStack(alignment: .leading, spacing: 2) {
                Text(kind.title)
                Text(kind.caption).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !granted {
                Button("Request…") { model.request(kind) }
                if model.requested.contains(kind) {
                    Button("Open System Settings") { model.openSystemSettings(kind) }
                }
            }
        }
    }
}
