import HunchCore
import HunchInput
import HunchModels
import SwiftUI

/// Privacy & Data: permissions, what Hunch can see and keep, and diagnostics.
struct PrivacyDataPane: View {
    let model: SettingsModel
    /// Other apps' key taps and the Secure Input owner; read on appear and on Refresh.
    @State private var keyDiagnostics = KeyDiagnostics.Snapshot()
    @State private var showingLogs = false
    @State private var savedSummary = ""

    var body: some View {
        Form {
            PermissionsSection(settings: model)
            PrivacySection(settings: model)
            Section("Diagnostics") {
                Toggle(isOn: model.bind(\.debugLogging)) {
                    Text("Debug logging")
                    if model.settings.debugLogging {
                        Text(PrivacySummary.debugLoggingDisclaimer)
                    }
                }
                .searchAnchor("privacy.debugLogging")
                LabeledContent {
                    Button("Show\u{2026}") { showingLogs = true }
                } label: {
                    Text("Saved logs")
                    Text(savedSummary)
                }
                .searchAnchor("privacy.savedLogs")
                .onAppear { savedSummary = SavedLogsSheet.summary() }
                LabeledContent {
                    Button("Diagnostic console\u{2026}") { DiagnosticConsoleController.shared.show() }
                } label: {
                    SettingLabel("Diagnostic console", info: "Shows what went into each model request and what came out, live, while its window is open. Kept in memory only and thrown away when you close it; nothing is saved.")
                }
                .searchAnchor("privacy.console")
                LabeledContent("Apps that intercept keys") {
                    Button("Refresh") { keyDiagnostics = KeyDiagnostics.snapshot() }
                }
                .searchAnchor("privacy.interceptors")
                .onAppear { keyDiagnostics = KeyDiagnostics.snapshot() }
                if keyDiagnostics.rows.isEmpty {
                    Text(DiagnosticsWording.noInterceptors).foregroundStyle(.secondary)
                } else {
                    ForEach(keyDiagnostics.rows) { row in
                        LabeledContent {
                            if let warning = row.warning {
                                Label(warning, systemImage: "exclamationmark.triangle")
                                    .foregroundStyle(.secondary)
                            }
                        } label: {
                            Text(row.name)
                            Text(row.caption)
                        }
                    }
                }
                if let secureInput = keyDiagnostics.secureInput {
                    Text(secureInput)
                }
            }
        }
        .formStyle(.grouped)
        .searchScrollTarget("privacy")
        .sheet(isPresented: $showingLogs, onDismiss: { savedSummary = SavedLogsSheet.summary() }) {
            SavedLogsSheet()
        }
    }
}

/// What Hunch can see, what it keeps, and what leaves this Mac, following the current
/// permissions and settings. (A first version; more privacy controls will go here.)
struct PrivacySection: View {
    let settings: SettingsModel
    @State private var permissions = PermissionsModel()
    @State private var updates = UpdateController.shared

    var body: some View {
        let s = settings.settings
        Section {
            block("What Hunch can see",
                  PermissionsModel.privacyItems(granted: permissions.granted, settings: s)
                      + Self.seeExtras(granted: permissions.granted, settings: s))
            block("What stays on this Mac",
                  PrivacySummary.kept(settings: s, logsSaved: SavedLogs.anySaved()).map { .init(nil, $0) })
            block("What leaves this Mac",
                  PrivacySummary.leaves(settings: s, catalogHost: ModelCatalog.host,
                                        automaticUpdates: updates.automaticChecks))
        } header: {
            Text("Privacy").searchAnchor("privacy.privacy")
        }
        .onAppear { permissions.startPolling() }
        .onDisappear { permissions.stopPolling() }
    }

    /// A heading, then one row per item: a bold label over a short grey sentence or two.
    private func block(_ title: String, _ items: [PrivacySummary.Item]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            // By position: two online direct prompts share the same sentence (code-review-3 P2-21).
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                VStack(alignment: .leading, spacing: 2) {
                    if let label = item.label { Text(label).fontWeight(.medium) }
                    Text(SettingsLinks.text(item.text)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
    }

    nonisolated static func seeExtras(granted: [PermissionsModel.Kind: Bool], settings: HunchSettings) -> [PrivacySummary.Item] {
        var out: [PrivacySummary.Item] = []
        if settings.dictation.enabled {
            out.append(.init("Microphone", (granted[.microphone] ?? false)
                ? "Only while you dictate. Turned into text on this Mac; the audio isn\u{2019}t saved."
                : "Not allowed: dictation can\u{2019}t hear you."))
        }
        if settings.clipboardContextEnabled {
            out.append(.init("Clipboard", "Plain text copied in the last 5 minutes. Password-manager copies and "
                             + "secret-looking text are skipped. Nothing is stored."))
        }
        if settings.windowTitleContextEnabled {
            out.append(.init("Window titles", "The title of the window you\u{2019}re typing in, such as an email "
                             + "subject. In memory only."))
        }
        out.append(.init("Never", "Password fields and other secure text."))
        return out
    }
}
