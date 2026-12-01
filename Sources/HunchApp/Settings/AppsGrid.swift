import AppKit
import HunchCore
import HunchPolicy
import SwiftUI
import UniformTypeIdentifiers

/// Settings → Apps & Sites as icons: category folders first, then the apps and websites under No
/// category. A folder opens over the grid. Drag an icon onto a folder to put it in that category,
/// onto another icon to make a new category with both, or out of an open folder to take it out.
struct AppsGrid: View {
    let model: AppsModel
    let search: String
    @Binding var openFolder: String?
    let confirmRemove: (PolicyKey) -> Void
    let addApp: (String?) -> Void
    let addSite: (String?) -> Void

    @FocusState private var focus: String?
    @Environment(\.colorScheme) private var colorScheme
    @State private var columns = 6
    @State private var leaveTimer: Task<Void, Never>?
    /// The websites the "contact these sites?" alert is about; nil = no alert.
    @State private var confirmFetch: [String]?
    @State private var fetching = false
    @State private var fetchNote: String?

    private var searching: Bool { !search.trimmingCharacters(in: .whitespaces).isEmpty }

    private func matches(_ key: PolicyKey) -> Bool {
        if model.title(key).localizedCaseInsensitiveContains(search) { return true }
        if case .app(let id) = key { return id.localizedCaseInsensitiveContains(search) }
        return false
    }

    private var appKeys: [PolicyKey] { model.apps.map { .app(bundleID: $0.bundleID) } }

    /// What the main grid shows: folders, apps, websites. While searching, the matching folders
    /// (by name or by an app in them), then every matching app and website, whatever its category.
    private var main: (folders: [String], apps: [PolicyKey], sites: [PolicyKey]) {
        if searching {
            let folders = model.categoryNames.filter { name in
                name.localizedCaseInsensitiveContains(search) || model.members(of: name).contains(where: matches)
            }
            return (folders, appKeys.filter(matches), model.sites.filter(matches))
        }
        return (model.categoryNames, appKeys.filter { model.category($0) == nil },
                model.sites.filter { model.category($0) == nil })
    }

    private func contents(of name: String) -> (apps: [PolicyKey], sites: [PolicyKey]) {
        let members = model.members(of: name)
        return (members.filter { if case .app = $0 { true } else { false } }.sorted(by: byTitle),
                members.filter { if case .domain = $0 { true } else { false } }.sorted(by: byTitle))
    }

    private func byTitle(_ a: PolicyKey, _ b: PolicyKey) -> Bool {
        model.title(a).localizedCaseInsensitiveCompare(model.title(b)) == .orderedAscending
    }

    var body: some View {
        let shown = main
        ZStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    tileGrid(shown.folders.map { .folder($0) } + shown.apps.map { .place($0) })
                    if !shown.sites.isEmpty {
                        WebsitesDivider { fetchButton }
                        tileGrid(shown.sites.map { .place($0) })
                    }
                    if searching && shown.folders.isEmpty && shown.apps.isEmpty && shown.sites.isEmpty {
                        Text("No matches.").font(.callout).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).padding(.top, 40)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // Dropping on empty space in the main grid takes the icon out of its category.
            .dropDestination(for: String.self) { items, _ in
                drop(items, onto: nil)
            }
            .onGeometryChange(for: Int.self) { proxy in
                max(1, Int((proxy.size.width - 32 + Self.spacing) / (Self.tileWidth + Self.spacing)))
            } action: { columns = $0 }
            .onMoveCommand { move($0, in: shown.folders.map(Tile.folder) + shown.apps.map(Tile.place)
                                   + shown.sites.map(Tile.place)) }
            .allowsHitTesting(openFolder == nil)
            .accessibilityHidden(openFolder != nil)

            if let name = openFolder {
                folderOverlay(name)
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
            }
        }
        .animation(.easeOut(duration: 0.18), value: openFolder)
        .alert(fetchTitle, isPresented: Binding(get: { confirmFetch != nil }, set: { if !$0 { confirmFetch = nil } })) {
            Button("Fetch") { if let sites = confirmFetch { fetch(sites) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(fetchMessage)
        }
        .onChange(of: openFolder) { _, name in
            focus = name.map { Tile.place(contents(of: $0).apps.first ?? .category(name: $0)).id }
                ?? focus
        }
    }

    // MARK: Tiles

    fileprivate enum Tile: Identifiable, Hashable {
        case folder(String)
        case place(PolicyKey)
        var id: String {
            switch self {
            case .folder(let name): "cat:" + name
            case .place(let key): DragKey.string(key)
            }
        }
    }

    nonisolated static let tileWidth: CGFloat = 84
    nonisolated static let spacing: CGFloat = 8

    private func tileGrid(_ tiles: [Tile]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.tileWidth, maximum: Self.tileWidth),
                                     spacing: Self.spacing, alignment: .top)],
                  alignment: .leading, spacing: 12) {
            ForEach(tiles) { tile in
                switch tile {
                case .folder(let name): folderTile(name)
                case .place(let key): placeTile(key)
                }
            }
        }
    }

    private func folderTile(_ name: String) -> some View {
        let items = contents(of: name)
        let keys = items.apps + items.sites
        return TileFrame(focused: focus == Tile.folder(name).id, onDrop: { drop($0, onto: name) }) { targeted in
            FolderIcon(model: model, keys: Array(keys.prefix(4)), targeted: targeted)
        } title: {
            Text(name)
        }
        .focusable()
        // The squircle in TileFrame is the focus ring; without this the system draws its own square box too.
        .focusEffectDisabled()
        .focused($focus, equals: Tile.folder(name).id)
        .onTapGesture { openFolder = name }
        .onKeyPress(.return) { openFolder = name; return .handled }
        .onKeyPress(.space) { openFolder = name; return .handled }
        .contextMenu {
            Button("Open") { openFolder = name }
            Button("Settings\u{2026}") { model.selection = .category(name: name) }
            folderMenuItems(name)
        }
        .help(model.isPreset(name) ? "\(name) (built-in category). Click to open; drop an icon here to put it in."
              : "\(name). Click to open; drop an icon here to put it in.")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name) folder, \(keys.count == 1 ? "1 item" : "\(keys.count) items")")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { openFolder = name }
        .accessibilityAction(named: "Settings") { model.selection = .category(name: name) }
    }

    @ViewBuilder private func folderMenuItems(_ name: String) -> some View {
        Divider()
        Button("Add App\u{2026}") { addApp(name) }
        Button("Add Website\u{2026}") { addSite(name) }
        if !model.isPreset(name) {
            Divider()
            Button("Rename\u{2026}") { model.naming = .rename(name) }
            Button("Delete\u{2026}", role: .destructive) { confirmRemove(.category(name: name)) }
        }
    }

    private func placeTile(_ key: PolicyKey) -> some View {
        let off = model.isOff(key)
        let category = model.category(key)
        return TileFrame(focused: focus == Tile.place(key).id, onDrop: { items in
            guard let dragged = items.compactMap(DragKey.key).first, dragged != key else { return false }
            model.naming = .group(dragged, key)
            return true
        }) { targeted in
            PlaceIcon(model: model, key: key, size: 48)
                .opacity(off ? 0.4 : 1)
                .overlay(alignment: .bottomTrailing) { if off { OffBadge().offset(x: 4, y: 4) } }
                .overlay {
                    // Holding an icon over another: they'd make a new category together.
                    if targeted {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(.quaternary).padding(-8)
                    }
                }
        } title: {
            Text(model.shortTitle(key))
        }
        .focusable()
        // The squircle in TileFrame is the focus ring; without this the system draws its own square box too.
        .focusEffectDisabled()
        .focused($focus, equals: Tile.place(key).id)
        .onTapGesture { model.selection = key }
        .onKeyPress(.return) { model.selection = key; return .handled }
        .onKeyPress(.space) { model.selection = key; return .handled }
        .draggable(DragKey.string(key)) {
            PlaceIcon(model: model, key: key, size: 48)
        }
        .contextMenu {
            Button("Settings\u{2026}") { model.selection = key }
            Menu("Category") { CategoryChoices(model: model, key: key) }
            if case .domain(let pattern) = key {
                Button("Fetch Icon\u{2026}") { confirmFetch = [pattern] }.disabled(fetching)
            }
            Divider()
            Button("Remove\u{2026}", role: .destructive) { confirmRemove(key) }
        }
        .help(placeHelp(key, off: off, category: category))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(placeLabel(key, off: off, category: category))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { model.selection = key }
    }

    private func placeHelp(_ key: PolicyKey, off: Bool, category: String?) -> String {
        var parts = [model.title(key)]
        if case .domain = key, model.shortTitle(key) != SiteIdentity.label(forPattern: model.title(key)) {
            parts = ["\(model.shortTitle(key)) (\(model.title(key)))"]
        }
        if off { parts.append("Hunch is off here.") }
        parts.append("Click for its settings. Drag it onto a folder to move it, or onto another icon to make a category.")
        return parts.joined(separator: " ")
    }

    private func placeLabel(_ key: PolicyKey, off: Bool, category: String?) -> String {
        var parts = [model.shortTitle(key).replacingOccurrences(of: "\u{200B}", with: "")]
        if case .domain = key { parts.append("website \(model.title(key))") }
        parts.append(category ?? "No category")
        if off { parts.append("Hunch is off here") }
        return parts.joined(separator: ", ")
    }

    // MARK: Open folder

    private func folderOverlay(_ name: String) -> some View {
        let items = contents(of: name)
        return ZStack {
            // Clicking outside closes; dropping an icon here takes it out of the folder; holding it here
            // a moment closes the folder so it can be dropped on another one.
            Color.black.opacity(colorScheme == .dark ? 0.45 : 0.22)
                .contentShape(Rectangle())
                .onTapGesture { openFolder = nil }
                .dropDestination(for: String.self) { items, _ in
                    leaveTimer?.cancel()
                    return drop(items, onto: nil)
                } isTargeted: { inside in
                    leaveTimer?.cancel()
                    guard inside else { return }
                    leaveTimer = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(700))
                        if !Task.isCancelled { openFolder = nil }
                    }
                }
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text(name).font(.title2.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button {
                        model.selection = .category(name: name)
                    } label: {
                        Label("Category Settings", systemImage: "gearshape")
                    }
                    .help("Edit \(name)\u{2019}s settings. Apps and websites in it follow them.")
                    Menu {
                        folderMenuItems(name)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel("More")
                    Button { openFolder = nil } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.borderless)
                        .help("Close")
                        .accessibilityLabel("Close folder")
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if items.apps.isEmpty && items.sites.isEmpty {
                            Text("No apps or websites yet. Drag icons here, or use \u{201C}+\u{201D} to add one.")
                                .font(.callout).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, minHeight: 90)
                        }
                        if !items.apps.isEmpty { tileGrid(items.apps.map { .place($0) }) }
                        if !items.sites.isEmpty {
                            WebsitesDivider { fetchButton }
                            tileGrid(items.sites.map { .place($0) })
                        }
                    }
                    .padding(.vertical, 4)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .padding(18)
            .frame(width: min(520, CGFloat(max(columns, 2)) * 100), alignment: .top)
            .frame(maxHeight: 420, alignment: .top)
            .fixedSize(horizontal: false, vertical: true)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.separator, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.18), radius: 18, y: 6)
            // Dropping inside the panel's empty space puts the icon in this folder.
            .dropDestination(for: String.self) { items, _ in
                leaveTimer?.cancel()
                return drop(items, onto: name)
            } isTargeted: { if $0 { leaveTimer?.cancel() } }
            .onMoveCommand { move($0, in: (items.apps + items.sites).map(Tile.place)) }
            .onExitCommand { openFolder = nil }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(name) folder")
            .accessibilityAddTraits(.isModal)
        }
    }

    // MARK: Website icons

    private var allSitePatterns: [String] {
        model.sites.compactMap { if case .domain(let p) = $0 { p } else { nil } }
    }

    @ViewBuilder private var fetchButton: some View {
        if fetching {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Fetching\u{2026}").font(.callout).foregroundStyle(.secondary)
            }
        } else if let fetchNote {
            Text(fetchNote).font(.callout).foregroundStyle(.secondary)
        } else {
            Button("Fetch Website Icons\u{2026}") { confirmFetch = allSitePatterns }
                .controlSize(.small)
                .help("Gets each listed website\u{2019}s icon and short name from the site. Hunch asks before contacting any site.")
        }
    }

    private var fetchTitle: String {
        guard let sites = confirmFetch else { return "" }
        return sites.count == 1 ? "Contact \(sites[0]) for its icon?" : "Contact \(sites.count) websites for their icons?"
    }

    private var fetchMessage: String {
        let sites = confirmFetch ?? []
        let list = sites.count <= 8 ? sites.joined(separator: ", ")
            : sites.prefix(8).joined(separator: ", ") + " and \(sites.count - 8) more"
        return "Hunch will connect to \(sites.count == 1 ? "this website" : "each website") (\(list)) and download its front page, "
            + "icon and short name. No cookies or account are used, and nothing you typed is sent. The website "
            + "can see your IP address, as when you visit it."
    }

    private func fetch(_ sites: [String]) {
        fetching = true
        fetchNote = nil
        Task {
            let got = await model.siteIcons.fetch(patterns: sites)
            fetching = false
            fetchNote = sites.count == 1 ? (got == 1 ? "Icon fetched" : "No icon found")
                : "Icons for \(got) of \(sites.count)"
            try? await Task.sleep(for: .seconds(4))
            fetchNote = nil
        }
    }

    // MARK: Drop and keys

    /// Puts each dropped app or website into `category` (nil = No category).
    @discardableResult
    private func drop(_ items: [String], onto category: String?) -> Bool {
        let keys = items.compactMap(DragKey.key).filter(\.isPlace)
        guard !keys.isEmpty else { return false }
        for key in keys where !sameCategory(model.category(key), category) {
            model.setCategory(category, for: key)
        }
        return true
    }

    private func sameCategory(_ a: String?, _ b: String?) -> Bool {
        switch (a, b) {
        case (nil, nil): true
        case let (a?, b?): AppCategories.same(a, b)
        default: false
        }
    }

    /// Arrow keys move the focus through the icons, row by row.
    private func move(_ direction: MoveCommandDirection, in tiles: [Tile]) {
        guard !tiles.isEmpty else { return }
        let ids = tiles.map(\.id)
        guard let current = focus, let i = ids.firstIndex(of: current) else { focus = ids.first; return }
        let next: Int = switch direction {
        case .left: i - 1
        case .right: i + 1
        case .up: i - columns
        case .down: i + columns
        @unknown default: i
        }
        if ids.indices.contains(next) { focus = ids[next] }
    }
}

// MARK: - Pieces

/// An icon over its name, with a focus ring and a highlight while something is dragged over it.
private struct TileFrame<Icon: View, Title: View>: View {
    let focused: Bool
    /// Something dropped on the tile; true when it was taken.
    let onDrop: ([String]) -> Bool
    @ViewBuilder let icon: (_ targeted: Bool) -> Icon
    @ViewBuilder let title: () -> Title
    @State private var targeted = false

    init(focused: Bool, onDrop: @escaping ([String]) -> Bool,
         @ViewBuilder icon: @escaping (_ targeted: Bool) -> Icon, @ViewBuilder title: @escaping () -> Title) {
        self.focused = focused
        self.onDrop = onDrop
        self.icon = icon
        self.title = title
    }

    var body: some View {
        VStack(spacing: 6) {
            icon(targeted).frame(width: 56, height: 56)
            title()
                .font(.caption)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .truncationMode(.middle)
                .frame(width: AppsGrid.tileWidth - 4)
        }
        .padding(.vertical, 6)
        .frame(width: AppsGrid.tileWidth)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(focused ? AnyShapeStyle(.selection.opacity(0.25)) : AnyShapeStyle(.clear))
        }
        .overlay {
            if focused {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
            }
        }
        .contentShape(Rectangle())
        .focusEffectDisabled()
        .dropDestination(for: String.self) { items, _ in
            targeted = false
            return onDrop(items)
        } isTargeted: { targeted = $0 }
    }
}

/// A folder: a rounded square with up to four small icons of what's in it.
private struct FolderIcon: View {
    let model: AppsModel
    let keys: [PolicyKey]
    let targeted: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 13, style: .continuous)
            .fill(.quaternary)
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(.separator, lineWidth: 0.5))
            .overlay {
                Grid(horizontalSpacing: 4, verticalSpacing: 4) {
                    GridRow { slot(0); slot(1) }
                    GridRow { slot(2); slot(3) }
                }
            }
            .frame(width: 52, height: 52)
            .scaleEffect(targeted ? 1.12 : 1)
            .animation(.easeOut(duration: 0.12), value: targeted)
    }

    @ViewBuilder private func slot(_ i: Int) -> some View {
        if keys.indices.contains(i) {
            PlaceIcon(model: model, key: keys[i], size: 19)
        } else {
            Color.clear.frame(width: 19, height: 19)
        }
    }
}

/// An app's icon (a dashed square when it isn't installed), or a globe for a website.
struct PlaceIcon: View {
    let model: AppsModel
    let key: PolicyKey
    let size: CGFloat

    var body: some View {
        Group {
            switch key {
            case .app(let id):
                if let url = model.apps.first(where: { $0.bundleID == id })?.installedURL {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable()
                } else {
                    Image(systemName: "app.dashed").resizable().scaledToFit().foregroundStyle(.secondary)
                        .padding(size * 0.08)
                }
            case .domain(let pattern):
                if let image = model.siteIcons.icon(forPattern: pattern) {
                    Image(nsImage: image).resizable()
                        .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
                } else {
                    globe
                }
            case .category:
                Image(systemName: "folder").resizable().scaledToFit().foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
    }

    private var globe: some View {
                Image(systemName: "globe").resizable().scaledToFit()
                    .foregroundStyle(.secondary)
                    .padding(size * 0.18)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
    }
}

/// The small grey slash on an icon where Hunch does nothing.
private struct OffBadge: View {
    var body: some View {
        Image(systemName: "nosign")
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 18, height: 18)
            .background(Circle().fill(Color.gray))
            .overlay(Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
            .accessibilityHidden(true)
    }
}

/// "Websites", with a rule, above the websites in the grid and in a folder; the fetch button at its end.
private struct WebsitesDivider<Trailing: View>: View {
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 8) {
            Text("Websites").font(.callout.weight(.medium)).foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            Rectangle().fill(.secondary.opacity(0.35)).frame(height: 1)
            trailing()
        }
    }
}

/// An app or website as dragged text ("app:<bundle ID>", "site:<pattern>").
enum DragKey {
    static func string(_ key: PolicyKey) -> String {
        switch key {
        case .app(let id): "hunch-app:" + id
        case .domain(let pattern): "hunch-site:" + pattern
        case .category(let name): "hunch-category:" + name
        }
    }

    static func key(_ string: String) -> PolicyKey? {
        if string.hasPrefix("hunch-app:") { return .app(bundleID: String(string.dropFirst(10))) }
        if string.hasPrefix("hunch-site:") { return .domain(pattern: String(string.dropFirst(11))) }
        return nil
    }
}
