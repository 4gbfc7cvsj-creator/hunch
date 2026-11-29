import AppKit
import HunchCore
import HunchScreen
import Observation
import SwiftUI

/// The learned footers (`LearnedFooterStore`, crunch job 28) as Settings shows them. Nil store: the
/// switch is off and the section is hidden.
@MainActor
@Observable
final class LearnedFootersPaneState {
    static let shared = LearnedFootersPaneState()

    struct Row: Identifiable {
        var app: String
        var entry: LearnedFooterStore.Entry
        var id: String { app + "|" + entry.unit.anchor.rawValue + "|" + entry.unit.text }
    }

    private(set) var rows: [Row] = []
    private(set) var store: LearnedFooterStore?

    func attach(_ store: LearnedFooterStore) {
        self.store = store
        reload()
        store.onChange = { [weak self] in Task { @MainActor in self?.reload() } }
    }

    func reload() {
        rows = store?.all().map { Row(app: $0.app, entry: $0.entry) } ?? []
    }
}

/// "Learned interface text" in Learned data: lines an app keeps showing next to the text field
/// (a status line, a model picker) that Hunch learned to leave out of the screen text; delete one or all.
struct LearnedFootersEditor: View {
    private let state = LearnedFootersPaneState.shared
    @State private var confirmDeleteAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Table(state.rows) {
                TableColumn("App") { row in Text(ChatAvatarsEditor.appName(row.app)) }.width(110)
                TableColumn("Text left out") { row in
                    Text(Self.shown(row.entry.unit)).foregroundStyle(.secondary).help(Self.anchorHelp(row.entry.unit))
                }
                TableColumn("Learned") { row in
                    Text(row.entry.learnedAt, format: .relative(presentation: .named))
                }.width(110)
                TableColumn("") { row in
                    Button(role: .destructive) { state.store?.delete(app: row.app, unit: row.entry.unit) } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .help("Delete this line; Hunch can learn it again")
                }.width(30)
            }
            .frame(height: 140)
            HStack {
                Button("Delete All\u{2026}", role: .destructive) { confirmDeleteAll = true }
                    .disabled(state.rows.isEmpty)
                    .confirmationDialog("Delete all learned interface text?", isPresented: $confirmDeleteAll) {
                        Button("Delete All", role: .destructive) { state.store?.clear() }
                    } message: {
                        Text("These lines show up in the screen text again until Hunch learns them again. This can't be undone.")
                    }
            }
            Text("Some apps show the same line next to the text field in every chat, like a status line or a model "
                 + "picker. When Hunch sees one in three different chats of an app, it leaves it out of what it reads "
                 + "on screen. Only that line is saved (numbers left out as #), never your messages. Only with Screen "
                 + "awareness and Learn from my writing on.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { state.reload() }
    }

    /// "… has notifications silenced" for a line end, "Opus #.# • Medium • Auto" for a whole line.
    static func shown(_ unit: LearnedFooters.Unit) -> String {
        switch unit.anchor {
        case .whole: return unit.text
        case .end: return "\u{2026} " + unit.text
        case .start: return unit.text + " \u{2026}"
        }
    }

    static func anchorHelp(_ unit: LearnedFooters.Unit) -> String {
        switch unit.anchor {
        case .whole: return "Left out when a line next to the field reads like this"
        case .end: return "Left out when a line next to the field ends like this"
        case .start: return "Left out when a line next to the field starts like this"
        }
    }
}
