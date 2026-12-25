import HunchCore
import HunchMacros
import Observation
import SwiftUI

/// The Macros page's demo box: types a macro, shows its result after the cursor like the app does, and
/// Tab puts it in place of what was typed. The results are the real ones. Off or Reduce Motion: still.
struct MacrosDemoView: View {
    let settings: MacroSettings
    /// Show this example with its result up instead of running; for snapshots.
    var frozen: Int?

    @State private var runner = MacrosDemoRunner()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct RunKey: Equatable {
        let settings: MacroSettings
        let still: Bool
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 0) {
                Text(runner.text)
                Rectangle().fill(Color.accentColor).frame(width: 1.5, height: 19).padding(.leading, 1)
                if let ghost = runner.ghost {
                    Text(ghost).foregroundStyle(.secondary)
                        .overlay(alignment: .bottom) {
                            DemoKeyCap(pressed: runner.keyPressed).offset(y: 30).fixedSize()
                        }
                }
                Spacer(minLength: 0)
            }
            .font(.system(size: 16))
            .lineLimit(1)
            .opacity(settings.enabled ? runner.opacity : 0.55)
            Group {
                if settings.enabled {
                    Color.clear
                } else {
                    Label("Macros are off, so everything stays as typed.", systemImage: "pause.circle")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .frame(height: 24, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .demoBox(height: 84)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .task(id: RunKey(settings: settings, still: reduceMotion || frozen != nil)) {
            if !settings.enabled || reduceMotion || frozen != nil {
                runner.freeze(frozen ?? 0, settings)
            } else {
                await runner.run(settings)
            }
        }
    }

    private var accessibilityText: String {
        guard settings.enabled else { return "Macros are off, so everything stays as typed." }
        let example = MacrosDemo.script[0]
        let result = MacrosDemo.result(of: example, settings: settings)?.text ?? ""
        return "Macros demo: \(MacrosDemo.typed(example, settings: settings)) becomes \(result) with Tab."
    }
}

/// Plays the script. Cancelling its task (a change of settings, leaving the page) stops it at once.
@MainActor
@Observable
private final class MacrosDemoRunner {
    private(set) var text = ""
    private(set) var ghost: String?
    private(set) var keyPressed = false
    private(set) var opacity = 1.0

    func run(_ settings: MacroSettings) async {
        do {
            while true {
                for example in MacrosDemo.script { try await play(example, settings) }
            }
        } catch {}
    }

    private func play(_ example: MacrosDemo.Example, _ settings: MacroSettings) async throws {
        guard let result = MacrosDemo.result(of: example, settings: settings) else {
            try await Task.sleep(for: .seconds(1))
            return
        }
        text = example.before
        ghost = nil
        keyPressed = false
        opacity = 1
        try await Task.sleep(for: .milliseconds(600))
        for (i, ch) in MacrosDemo.typed(example, settings: settings).enumerated() {
            text.append(ch)
            try await Task.sleep(for: .milliseconds(70 + (i * 37) % 50))
        }
        try await Task.sleep(for: .milliseconds(150))
        ghost = result.display
        try await Task.sleep(for: .milliseconds(1400))
        withAnimation(.easeOut(duration: 0.1)) { keyPressed = true }
        try await Task.sleep(for: .milliseconds(180))
        text = example.before + result.text
        ghost = nil
        try await Task.sleep(for: .seconds(1.8))
        withAnimation(.easeInOut(duration: 0.3)) { opacity = 0 }
        try await Task.sleep(for: .milliseconds(400))
    }

    /// One still frame: the macro typed, and its result after the cursor while macros are on.
    func freeze(_ index: Int, _ settings: MacroSettings) {
        let example = MacrosDemo.script[index]
        text = example.before + MacrosDemo.typed(example, settings: settings)
        ghost = settings.enabled ? MacrosDemo.result(of: example, settings: settings)?.display : nil
        keyPressed = false
        opacity = 1
    }
}
