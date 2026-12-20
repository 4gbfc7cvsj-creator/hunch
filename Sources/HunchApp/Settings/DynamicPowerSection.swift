import HunchCore
import HunchModels
import SwiftUI

/// "Dynamic Power Mode" at the top of Settings → Performance & Models: the switch, then (only
/// while it is on) what it uses now, the Language Model and Speech to Text models for Performance and
/// for Efficiency, and the signals with their thresholds.
struct DynamicPowerSection: View {
    @Bindable var model: ModelsPaneModel
    let settings: SettingsModel

    private var dynamic: DynamicPowerSettings { settings.settings.dynamicPower }

    var body: some View {
        Section {
            Toggle(isOn: settings.bind(\.dynamicPower.enabled)) {
                SettingLabel("Dynamic Power Mode", info: "Switches to smaller Efficiency models on low battery or when the Mac is busy, and back "
                     + "to your Performance models when things calm down.\n\nBattery, Low Power Mode, memory and heat "
                     + "are reported by macOS, so watching them costs nothing. GPU load is checked every "
                     + "\(Int(DynamicPower.gpuSampleSeconds)) seconds while a model is loaded. Hunch's own work "
                     + "(suggestions, Write for me, dictation) is left out. It switches to Efficiency right away and "
                     + "back to Performance after a minute of calm.")
            }
            .searchAnchor("model.dynamicPower")
            if dynamic.enabled {
                nowLine
                modelPickers
                signals
            }
        } header: {
            Text("Performance")
        } footer: {
            if dynamic.enabled && !model.dynamicLanguageActive {
                FooterText("The Language Model uses an endpoint, so only Speech to Text follows Dynamic Power Mode.")
            }
        }
    }

    // MARK: Now

    @ViewBuilder private var nowLine: some View {
        LabeledContent("Now") {
            VStack(alignment: .trailing, spacing: 2) {
                Text(model.dynamicReason == nil ? "Performance" : "Efficiency")
                if let reason = model.dynamicReason {
                    Text(reason).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: Models

    /// The Performance block, then the Efficiency block, each with the Language Model and Speech to
    /// Text dropdowns side by side.
    @ViewBuilder private var modelPickers: some View {
        modeBlock("Performance", efficiency: false)
        modeBlock("Efficiency", efficiency: true)
    }

    private func modeBlock(_ title: String, efficiency: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            HStack(alignment: .top, spacing: 16) {
                column("Language Model") { languagePicker(efficiency: efficiency) }
                column("Speech to Text") { speechPicker(efficiency: efficiency) }
            }
        }
    }

    private func column(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Dropdown items that act instead of picking (crunch job 50).
    private static let addFileTag = "\u{0}add-file"
    private static let huggingFaceTag = "\u{0}hugging-face"
    private static let downloadPrefix = "\u{0}download:"

    /// Catalog models of `use` not downloaded yet, smallest last like the installed ones, with their progress.
    private func toDownload(_ use: ModelUse) -> [CatalogRow] {
        (model.catalog[use] ?? []).filter { $0.state != .downloaded }.sorted { $0.byteSize > $1.byteSize }
    }

    private static func progress(_ row: CatalogRow) -> Double? {
        if case .downloading(let f, _) = row.state { return f }
        return nil
    }

    /// The Efficiency picker's selection: the saved pick while it is installed, else "" (Automatic).
    static func shown(_ saved: String?, among installed: [String]) -> String {
        guard let saved, installed.contains(saved) else { return "" }
        return saved
    }

    /// One item of a picker, from its `DynamicPickerItems.Item`.
    @ViewBuilder private func itemView(_ item: DynamicPickerItems.Item, label: (String) -> String,
                                       catalog: [CatalogRow]) -> some View {
        switch item {
        case .installed(let tag):
            Text(label(tag)).tag(tag)
        case .download(let file, let progress):
            let row = catalog.first { $0.id == file }
            let name = row?.name ?? file
            if let progress {
                Text("Downloading \(name)\u{2026} \(Int((progress * 100).rounded()))%").tag(Self.downloadPrefix + file)
            } else {
                Text("Download \(name) (\(row?.size ?? ""))").tag(Self.downloadPrefix + file)
            }
        case .addFile:
            Text("Add Model File\u{2026}").tag(Self.addFileTag)
        case .huggingFace:
            Text("Download from Hugging Face\u{2026}").tag(Self.huggingFaceTag)
        }
    }

    /// The item tags that act rather than pick: true when `tag` was one of them (and it's been handled).
    private func handleAction(_ tag: String, use: ModelUse, efficiency: Bool) -> Bool {
        if tag == Self.addFileTag {
            // After the menu closes, so the open panel isn't started from inside it.
            DispatchQueue.main.async { model.addFile?(use == .speechToText ? .speechToText : .autocomplete) }
            return true
        }
        if tag == Self.huggingFaceTag {
            DispatchQueue.main.async { model.searchHuggingFace(.autocomplete) }
            return true
        }
        if tag.hasPrefix(Self.downloadPrefix) {
            let file = String(tag.dropFirst(Self.downloadPrefix.count))
            // Already downloading: picking it again does nothing (its progress shows under the picker).
            if let row = model.catalog[use]?.first(where: { $0.id == file }), Self.progress(row) == nil {
                model.pickAfterDownload[file] = efficiency
                model.download(file)
            }
            return true
        }
        return false
    }

    /// A line under a picker while one of its downloads runs.
    @ViewBuilder private func downloadingLine(_ catalog: [CatalogRow], efficiency: Bool) -> some View {
        ForEach(catalog.filter { Self.progress($0) != nil && model.pickAfterDownload[$0.id] == efficiency }) { row in
            if case .downloading(let f, _) = row.state {
                HStack(spacing: 6) {
                    ProgressView(value: f).frame(width: 60)
                    Text("\(row.name) \(Int((f * 100).rounded()))%").font(.caption).monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private func languagePicker(efficiency: Bool) -> some View {
        if !model.dynamicLanguageActive {
            Text("Uses an endpoint").foregroundStyle(.secondary)
        } else {
            let sizes = Dictionary(model.rows.map { ($0.id, $0.byteSize) }, uniquingKeysWith: { a, _ in a })
            let options = model.dynamicLanguageOptions.sorted { (sizes[$0] ?? 0) > (sizes[$1] ?? 0) }
            let label = { (tag: String) in
                let id = ModelEntryID(relativePath: tag)
                return Self.label(Self.languageName(id), sizes[id])
            }
            let catalog = toDownload(.autocomplete)
            let items = DynamicPickerItems.items(installed: options.map(\.relativePath),
                                                 recommended: catalog.map { ($0.id, Self.progress($0)) },
                                                 canAddFiles: model.canDownload)
            Picker("", selection: Binding<String>(
                get: {
                    // A pick that is no longer installed (removed outside Hunch) shows as Automatic, which is
                    // what applies (`DynamicPower.efficiencyModel` falls back to the smallest).
                    efficiency ? Self.shown(dynamic.languageEfficiencyModel, among: options.map(\.relativePath))
                        : (model.selected?.relativePath ?? "")
                },
                set: { tag in
                    if handleAction(tag, use: .autocomplete, efficiency: efficiency) { return }
                    if efficiency {
                        settings.set(\.dynamicPower.languageEfficiencyModel, to: tag.isEmpty ? nil : tag)
                    } else if let id = options.first(where: { $0.relativePath == tag }) {
                        model.selected = id
                        model.selectModel(id)
                    }
                })) {
                if efficiency {
                    Text("Automatic (smallest): " + (model.dynamicLanguageEfficiency.map { label($0.relativePath) } ?? "none")).tag("")
                } else if options.isEmpty {
                    Text("None installed").tag("")
                }
                pickerSections(items, label: label, catalog: catalog)
            }
            .labelsHidden()
            downloadingLine(catalog, efficiency: efficiency)
        }
    }

    /// Installed models, then a divider and the models to download, then a divider and the add items.
    @ViewBuilder private func pickerSections(_ items: [DynamicPickerItems.Item], label: @escaping (String) -> String,
                                             catalog: [CatalogRow]) -> some View {
        let installed = items.filter { if case .installed = $0 { true } else { false } }
        let downloads = items.filter { if case .download = $0 { true } else { false } }
        let adds = items.filter { $0 == .addFile || $0 == .huggingFace }
        ForEach(Array(installed.enumerated()), id: \.offset) { itemView($0.element, label: label, catalog: catalog) }
        if !downloads.isEmpty {
            Divider()
            ForEach(Array(downloads.enumerated()), id: \.offset) { itemView($0.element, label: label, catalog: catalog) }
        }
        if !adds.isEmpty {
            Divider()
            ForEach(Array(adds.enumerated()), id: \.offset) { itemView($0.element, label: label, catalog: catalog) }
        }
    }

    @ViewBuilder private func speechPicker(efficiency: Bool) -> some View {
        let downloaded = (model.catalog[.speechToText] ?? []).filter { $0.state == .downloaded }
            .sorted { $0.byteSize > $1.byteSize }
        let catalog = toDownload(.speechToText)
        let label = { (id: String) -> String in
            let row = downloaded.first { $0.id == id }
            return Self.label(row?.name ?? id, row?.byteSize)
        }
        // Speech models are whisper files: Hugging Face search (GGUF language models) doesn't list them,
        // and "Add Model File…" isn't offered for speech elsewhere either, so neither shows here.
        let items = DynamicPickerItems.items(installed: downloaded.map(\.id),
                                             recommended: catalog.map { ($0.id, Self.progress($0)) },
                                             canAddFiles: false, huggingFace: false)
        Picker("", selection: Binding<String>(
            get: {
                efficiency ? Self.shown(dynamic.speechEfficiencyModel, among: downloaded.map(\.id))
                    : (model.effectiveSpeechModel ?? "")
            },
            set: { id in
                if handleAction(id, use: .speechToText, efficiency: efficiency) { return }
                if efficiency {
                    settings.set(\.dynamicPower.speechEfficiencyModel, to: id.isEmpty ? nil : id)
                } else if !id.isEmpty {
                    model.speechSelected = id
                    model.selectSpeechModel(id)
                }
            })) {
            if efficiency {
                Text("Automatic (smallest): " + (model.dynamicSpeechEfficiency.map(label) ?? "none")).tag("")
            } else if downloaded.isEmpty {
                Text("None downloaded").tag("")
            }
            pickerSections(items, label: label, catalog: catalog)
        }
        .labelsHidden()
        .disabled(downloaded.isEmpty && !model.canDownload)
        downloadingLine(catalog, efficiency: efficiency)
    }

    /// "Qwen3-1.7B: 1.1 GB".
    private static func label(_ name: String, _ size: Int64?) -> String {
        guard let size, size > 0 else { return name }
        return "\(name): " + ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    private static func languageName(_ id: ModelEntryID) -> String {
        var file = (id.relativePath as NSString).lastPathComponent
        if file.lowercased().hasSuffix(".gguf") { file = String(file.dropLast(5)) }
        return file
    }

    // MARK: Signals

    /// Percent signals first, then the macOS levels, then Low Power Mode (no threshold).
    @ViewBuilder private var signals: some View {
        signal("Battery level", use: \.dynamicPower.useBattery,
               summary: "Efficiency at \(dynamic.batteryPercent)% or less") {
            Slider(value: percent(\.dynamicPower.batteryPercent), in: 5...95, step: 5) {
                EmptyView()
            } minimumValueLabel: { Text("5%") } maximumValueLabel: { Text("95%") }
        }
        signal("GPU load", use: \.dynamicPower.useGPU,
               summary: "Efficiency at \(dynamic.gpuPercent)% or more") {
            Slider(value: percent(\.dynamicPower.gpuPercent), in: 10...100, step: 5) {
                EmptyView()
            } minimumValueLabel: { Text("10%") } maximumValueLabel: { Text("100%") }
        }
        signal("Memory pressure", use: \.dynamicPower.useMemory,
               summary: "Efficiency at \(dynamic.memoryLevel.rawValue.capitalized)"
                   + (dynamic.memoryLevel == .critical ? "" : " or worse")) {
            Slider(value: level(\.dynamicPower.memoryLevel, Self.memoryLevels),
                   in: 0...Double(Self.memoryLevels.count - 1), step: 1) {
                EmptyView()
            } minimumValueLabel: { Text("Warning") } maximumValueLabel: { Text("Critical") }
        }
        signal("Heat", use: \.dynamicPower.useHeat,
               summary: "Efficiency at \(dynamic.heatLevel.rawValue.capitalized)"
                   + (dynamic.heatLevel == .critical ? "" : " or hotter")) {
            Slider(value: level(\.dynamicPower.heatLevel, Self.heatLevels),
                   in: 0...Double(Self.heatLevels.count - 1), step: 1) {
                EmptyView()
            } minimumValueLabel: { Text("Fair") } maximumValueLabel: { Text("Critical") }
        }
        Toggle("Low Power Mode", isOn: settings.bind(\.dynamicPower.useLowPowerMode))
            .toggleStyle(.checkbox)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static let memoryLevels: [MemoryPressureLevel] = [.warning, .critical]
    private static let heatLevels: [HeatLevel] = [.fair, .serious, .critical]

    /// A checkbox with the threshold in words beside it, and its slider underneath.
    private func signal(_ title: String, use: WritableKeyPath<HunchSettings, Bool> & Sendable, summary: String,
                        @ViewBuilder slider: () -> some View) -> some View {
        let on = settings.settings[keyPath: use]
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Toggle(title, isOn: settings.bind(use)).toggleStyle(.checkbox)
                Spacer()
                Text(summary).font(.caption).monospacedDigit().foregroundStyle(on ? .secondary : .tertiary)
            }
            slider().disabled(!on)
        }
    }

    /// An Int percent setting as the slider's Double.
    private func percent(_ key: WritableKeyPath<HunchSettings, Int> & Sendable) -> Binding<Double> {
        Binding(get: { Double(settings.settings[keyPath: key]) },
                set: { v in
                    let next = Int(v.rounded())
                    if next != settings.settings[keyPath: key] { settings.set(key, to: next) }
                })
    }

    /// A level setting as its position among `levels` (a level outside them reads as the nearest end).
    private func level<L: Comparable & Sendable>(_ key: WritableKeyPath<HunchSettings, L> & Sendable,
                                                 _ levels: [L]) -> Binding<Double> {
        Binding(get: {
                    let current = settings.settings[keyPath: key]
                    return Double(levels.firstIndex(of: current) ?? (current < levels[0] ? 0 : levels.count - 1))
                },
                set: { v in
                    let next = levels[min(max(0, Int(v.rounded())), levels.count - 1)]
                    if next != settings.settings[keyPath: key] { settings.set(key, to: next) }
                })
    }
}

/// In place of a model list while Dynamic Power Mode chooses for it.
struct DynamicChoosingNote: View {
    var body: some View {
        Label("Dynamic Power Mode is choosing", systemImage: "bolt.badge.automatic")
            .foregroundStyle(.red)
    }
}
