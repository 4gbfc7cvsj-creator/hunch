import AppKit
import HunchCore
import HunchMacros
import SwiftUI

// MARK: The choice

/// The first page: what Hunch is, then Quick Start (recommended models and settings) or Custom Setup
/// (the full tour). Quick Start starts its downloads as soon as it is chosen.
struct ChoicePage: View {
    let model: OnboardingModel

    var body: some View {
        VStack(spacing: 22) {
            PageHeader(
                art: .appIcon, title: "Welcome to Hunch",
                message: "Hunch predicts what you\u{2019}ll type next, polishes your drafts and turns speech "
                    + "into text, in almost any app. The AI runs on this Mac, so your words stay here.")
            HStack(alignment: .top, spacing: 14) {
                ChoiceCard(
                    symbol: "bolt", title: "Quick Start", badge: "Recommended",
                    text: "The recommended models and settings, in three short steps.") { model.chooseQuick() }
                ChoiceCard(
                    symbol: "slider.horizontal.3", title: "Custom Setup", badge: nil,
                    text: "Pick your models, then a page for each feature.") { model.chooseCustom() }
            }
            VStack(spacing: 6) {
                if let downloads = downloadsLine {
                    Text(downloads)
                        .font(.caption).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ModelsFolderLine(model: model)
            }
        }
        .onAppear { model.preparePicks() }
    }

    /// "Quick Start downloads A, B and C (4.9 GB)." Nil when everything is already here.
    private var downloadsLine: String? {
        let rows = model.quickStartDownloads
        guard !rows.isEmpty else { return nil }
        let names = ListFormatter.localizedString(byJoining: rows.map(\.name))
        let bytes = rows.reduce(Int64(0)) { $0 + $1.byteSize }
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return "Quick Start downloads \(names) (\(size))."
    }
}

/// One of the two ways through: a large button with a symbol, a title and a line under it.
private struct ChoiceCard: View {
    let symbol: String
    let title: String
    let badge: String?
    let text: String
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            VStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 28))
                    .foregroundStyle(Color.accentColor)
                    .frame(height: 34)
                Text(title).font(.title3.weight(.semibold))
                Text(badge ?? " ")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(badge == nil)
                Text(text)
                    .font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 18).padding(.vertical, 20)
            .frame(maxWidth: .infinity, minHeight: 170, alignment: .top)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.1)))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: Quick Start pages

/// Quick Start's second page: Open at Login, then the permissions the full tour asks for.
struct QuickPermissionsPage: View {
    let permissions: PermissionsModel

    var body: some View {
        VStack(spacing: 16) {
            PageHeader(
                art: .symbol("hand.raised"), title: "Allow Hunch to help",
                message: "Hunch reads the text around your cursor and sees the keys that accept suggestions. "
                    + "Everything stays on this Mac.")
            LoginItemToggle(maxWidth: nil)
            PermissionsList(permissions: permissions)
            Text(PermissionsPage.unlockNote)
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
    }
}

/// Quick Start's last page: the three features, on unless switched off here. Finish keeps the rest of
/// the settings as they are (a new install's defaults).
struct QuickFeaturesPage: View {
    let settings: SettingsModel

    var body: some View {
        VStack(spacing: 16) {
            PageHeader(
                art: .symbol("checklist"), title: "Ready to go",
                message: "Hunch starts with these on. Each one works by itself.")
            TourCard {
                row("Suggestions", "Finishes your sentence as you type. Press the key to accept.", \.enabled,
                    key: settings.settings.bindings.word?.displayName)
                Divider().padding(.leading, 14)
                row("Autocorrect", "Catches typos as you type.", \.autocorrectEnabled)
                Divider().padding(.leading, 14)
                row("Dictation", "Press the dictation shortcut and speak.", \.dictation.enabled,
                    key: settings.settings.dictation.shortcut?.displayName)
            }
            .frame(maxWidth: 520)
            TourCard {
                Text("Also worth trying").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    .padding(.horizontal, 14).padding(.top, 4)
                extra("Write for me", "Type a rough note, then press the key for a finished draft.",
                      key: settings.settings.bindings.writeForMe?.displayName)
                if settings.settings.macros.enabled {
                    Divider().padding(.leading, 14)
                    extra("Macros", "Type a sum after a slash; Tab puts in the answer.",
                          key: MacrosDemo.typed(MacrosDemo.script[0], settings: settings.settings.macros))
                }
            }
            .frame(maxWidth: 520)
            Text("Customize Hunch later in Settings from the menu bar.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// A feature without a switch here: what it does, and its key or what to type.
    private func extra(_ title: String, _ caption: String, key: String?) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(caption).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if let key { ShortcutKeyCap(keys: key) }
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
    }

    /// `key`: the feature's shortcut, shown as a key cap between the text and the switch (under the
    /// text when the row is too narrow), greyed while the feature is off.
    private func row(_ title: String, _ caption: String,
                     _ keyPath: WritableKeyPath<HunchSettings, Bool> & Sendable, key: String? = nil) -> some View {
        let on = settings.settings[keyPath: keyPath]
        let text = VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(caption).font(.caption).foregroundStyle(.secondary)
        }
        let toggle = Toggle(title, isOn: settings.bind(keyPath)).labelsHidden().toggleStyle(.switch)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                text.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 8)
                if let key { ShortcutKeyCap(keys: key, dimmed: !on) }
                toggle
            }
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    text
                    if let key { ShortcutKeyCap(keys: key, dimmed: !on) }
                }
                Spacer(minLength: 8)
                toggle
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }
}
