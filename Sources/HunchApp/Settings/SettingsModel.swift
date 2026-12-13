import Foundation
import HunchCore
import Observation

/// Observable mirror of the settings store for SwiftUI. Writes go through the store; external
/// changes (other code calling `store.update`) flow back through `changes()`.
@MainActor
@Observable
final class SettingsModel {
    private(set) var settings: HunchSettings
    /// Why the last change couldn't be saved (shown as an alert); nil once a save works again.
    private(set) var saveError: String?
    @ObservationIgnored private let store: any SettingsStoring
    @ObservationIgnored private let onChange: (HunchSettings) -> Void
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Text typed in a box, shown at once and saved after a pause (`setTyped`), by setting.
    @ObservationIgnored private var pending: [AnyKeyPath: @Sendable (inout HunchSettings) -> Void] = [:]
    @ObservationIgnored private var pendingTask: Task<Void, Never>?
    /// How long typing pauses before typed text is written to settings.json.
    static let typedSaveDelay: Duration = .milliseconds(600)

    init(store: any SettingsStoring, onChange: @escaping (HunchSettings) -> Void = { _ in }) {
        self.store = store
        self.settings = store.current()
        self.onChange = onChange
        let stream = store.changes()
        task = Task { [weak self] in
            for await value in stream {
                guard let self else { return }
                // A change from elsewhere keeps what is still being typed here.
                var next = value
                for edit in self.pending.values { edit(&next) }
                if next != self.settings { self.settings = next }
            }
        }
    }

    deinit { task?.cancel() }

    func set<V: Sendable>(_ keyPath: WritableKeyPath<HunchSettings, V> & Sendable, to value: V) {
        flushTyped()
        save { $0[keyPath: keyPath] = value }
    }

    /// Text typed in a box (About me, Custom instructions, a style's instructions): shown at once, and
    /// written once typing pauses (`typedSaveDelay`) rather than once per keystroke. Any other change,
    /// closing Settings or quitting writes it first (`flushTyped`).
    func setTyped<V: Sendable>(_ keyPath: WritableKeyPath<HunchSettings, V> & Sendable, to value: V) {
        settings[keyPath: keyPath] = value
        pending[keyPath] = { $0[keyPath: keyPath] = value }
        pendingTask?.cancel()
        pendingTask = Task { [weak self] in
            try? await Task.sleep(for: Self.typedSaveDelay)
            guard !Task.isCancelled else { return }
            self?.flushTyped()
        }
    }

    /// Writes typed text that is still waiting for a pause. Nothing happens when none is.
    func flushTyped() {
        pendingTask?.cancel()
        pendingTask = nil
        guard !pending.isEmpty else { return }
        let edits = Array(pending.values)
        pending = [:]
        save { s in for edit in edits { edit(&s) } }
    }

    /// Writes a change; a failure (a full disk, a settings file from a newer Hunch that this one may
    /// not overwrite) is shown rather than the control silently snapping back.
    private func save(_ mutate: @Sendable (inout HunchSettings) -> Void) {
        do {
            try store.update(mutate)
            saveError = nil
        } catch {
            saveError = error.localizedDescription
        }
        refresh()
    }

    func clearSaveError() { saveError = nil }

    /// Saves the provider list in the same write as its effect on the models picked from it: they
    /// follow an edited provider, and a removed one's features go back to this Mac (`ProviderSync`).
    func setProviders(_ list: [ProviderAccount]) {
        flushTyped()
        save { s in
            s.providers = list
            if let synced = ProviderSync.reconcile(s) { s = synced }
        }
    }

    private func refresh() {
        let fresh = store.current()
        if fresh != settings { settings = fresh }
        onChange(fresh)
    }
}

import SwiftUI

extension SettingsModel {
    func bind<V: Sendable>(_ keyPath: WritableKeyPath<HunchSettings, V> & Sendable) -> Binding<V> {
        Binding(get: { self.settings[keyPath: keyPath] }, set: { self.set(keyPath, to: $0) })
    }

    /// `bind` for a text box: saved once typing pauses (`setTyped`).
    func bindTyped<V: Sendable>(_ keyPath: WritableKeyPath<HunchSettings, V> & Sendable) -> Binding<V> {
        Binding(get: { self.settings[keyPath: keyPath] }, set: { self.setTyped(keyPath, to: $0) })
    }
}
