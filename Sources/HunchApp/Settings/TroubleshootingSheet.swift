import HunchInput
import SwiftUI

/// Privacy & Data → Diagnostics → Troubleshooting: tools for finding out why something doesn't work.
struct TroubleshootingSheet: View {
    @Environment(\.dismiss) private var dismiss
    /// Other apps' key taps and the Secure Input owner; read on appear and on Refresh.
    @State private var keyDiagnostics = KeyDiagnostics.Snapshot()

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    LabeledContent {
                        Button("Open\u{2026}") {
                            dismiss()
                            DiagnosticConsoleController.shared.show()
                        }
                    } label: {
                        SettingLabel("Diagnostic console", info: "Shows what went into each model request and what came out, live, while its window is open. Kept in memory only and thrown away when you close it; nothing is saved.")
                    }
                }
                Section {
                    LabeledContent("Apps that intercept keys") {
                        Button("Refresh") { keyDiagnostics = KeyDiagnostics.snapshot() }
                    }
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
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 540, height: 420)
        .onAppear { keyDiagnostics = KeyDiagnostics.snapshot() }
    }
}
