import AppKit
import HunchCore
import HunchSettingsStore
import SwiftUI

/// Opt-in, for looking at Performance & Models without the app running (crunch job 50): with
/// `GT_SNAPSHOT_MODELS=<folder>` set, the app writes the pane with Dynamic Power Mode on (a download
/// started from its picker in progress) as PNGs, light and dark, and exits. Sample data only; no model
/// files are read or touched.
@MainActor
enum ModelsPaneSnapshot {
    static func writeIfRequested() {
        guard let folder = ProcessInfo.processInfo.environment["GT_SNAPSHOT_MODELS"] else { return }
        let dir = URL(fileURLWithPath: folder)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for dark in [false, true] {
            let file = dir.appendingPathComponent("settings-\(dark ? "dark" : "light").json")
            try? FileManager.default.removeItem(at: file)
            let store = JSONSettingsStore(fileURL: file)
            try? store.update { $0.dynamicPower.enabled = true }
            render(ModelsPane(model: sample(), endpoints: [:], settings: SettingsModel(store: store)),
                   to: dir.appendingPathComponent("models-dynamic-\(dark ? "dark" : "light").png"), dark: dark)
            try? FileManager.default.removeItem(at: file)
        }
        exit(0)
    }

    private static func sample() -> ModelsPaneModel {
        let big = ModelEntryID(relativePath: "gemma-3n-E4B-it-Q5_K_M.gguf")
        let small = ModelEntryID(relativePath: "Qwen3-1.7B-Q4_K_M.gguf")
        let m = ModelsPaneModel(folderPath: "~/Models/Hunch", folderStateText: "2 models", rows: [
            ModelRow(id: big, name: big.relativePath, detail: "E4B · Q5_K_M", use: .writing, isRecommended: true,
                     byteSize: 5_800_000_000),
            ModelRow(id: small, name: small.relativePath, detail: "1.7B · Q4_K_M", use: .writing, byteSize: 1_100_000_000),
        ], selected: big)
        m.canDownload = true
        m.dynamicLanguageActive = true
        m.dynamicLanguageModel = big
        m.dynamicLanguageOptions = [big, small]
        m.dynamicLanguageEfficiency = small
        m.dynamicSpeechModel = "ggml-large-v3-turbo.bin"
        m.catalog = [
            .autocomplete: [
                CatalogRow(id: "gemma-3-1b-it-Q4_K_M.gguf", name: "Gemma 3 1B", detail: "1B · Q4_K_M", size: "0.8 GB",
                           reason: "", warnings: [], state: .downloading(fraction: 0.42, text: "0.3 of 0.8 GB"),
                           byteSize: 800_000_000),
            ],
            .speechToText: [
                CatalogRow(id: "ggml-large-v3-turbo.bin", name: "Large v3 Turbo", detail: "809M", size: "1.6 GB",
                           reason: "", warnings: [], state: .downloaded, byteSize: 1_600_000_000),
                CatalogRow(id: "ggml-base.bin", name: "Base", detail: "74M", size: "148 MB",
                           reason: "", warnings: [], state: .available, byteSize: 148_000_000),
            ],
        ]
        m.pickAfterDownload["gemma-3-1b-it-Q4_K_M.gguf"] = true
        return m
    }

    private static func render<V: View>(_ view: V, to url: URL, dark: Bool) {
        let size = CGSize(width: 680, height: 900)
        let page = view.frame(width: size.width, height: size.height).background(Color(nsColor: .windowBackgroundColor))
        let host = NSHostingView(rootView: page)
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [], backing: .buffered, defer: false)
        window.appearance = host.appearance
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
