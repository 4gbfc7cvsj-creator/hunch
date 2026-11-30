import AppKit
import HunchPolicy
import Observation

/// Icons and short names of listed websites, fetched from each site only when the user asks
/// (Apps & Sites → Fetch Website Icons…), kept on disk in `SiteIcons/` next to the other app data.
@MainActor
@Observable
final class SiteIconStore {
    struct Entry: Codable {
        var shortName: String?
        /// The icon's file in the folder; nil when the site had none Hunch could read.
        var iconFile: String?
        var fetchedAt: Date
    }

    private(set) var entries: [String: Entry] = [:]
    static let parallelFetches = 6
    @ObservationIgnored private var images: [String: NSImage] = [:]
    @ObservationIgnored private let folder: URL
    private var indexURL: URL { folder.appendingPathComponent("index.json") }

    init(folder: URL) {
        self.folder = folder
        if let data = try? Data(contentsOf: indexURL),
           let saved = try? JSONDecoder().decode([String: Entry].self, from: data) {
            entries = saved
        }
    }

    static let shared = SiteIconStore(folder: FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Hunch/SiteIcons"))

    func icon(forPattern pattern: String) -> NSImage? {
        guard let host = SiteIdentity.host(ofPattern: pattern), let file = entries[host]?.iconFile else { return nil }
        if let image = images[host] { return image }
        let image = NSImage(contentsOf: folder.appendingPathComponent(file))
        images[host] = image
        return image
    }

    func shortName(forPattern pattern: String) -> String? {
        SiteIdentity.host(ofPattern: pattern).flatMap { entries[$0]?.shortName }
    }

    /// Forgets a site's icon and name (the site was removed from the list).
    func forget(pattern: String) {
        guard let host = SiteIdentity.host(ofPattern: pattern), let entry = entries.removeValue(forKey: host) else { return }
        if let file = entry.iconFile { try? FileManager.default.removeItem(at: folder.appendingPathComponent(file)) }
        images[host] = nil
        save()
    }

    /// Contacts each site (its front page, its manifest and icon files only, no cookies) and keeps
    /// what it finds. Returns how many sites gave an icon.
    @discardableResult
    func fetch(patterns: [String]) async -> Int {
        let hosts = Array(Set(patterns.compactMap(SiteIdentity.host(ofPattern:)))).filter(SiteIdentity.isPublicHost).sorted()
        var got = 0
        await withTaskGroup(of: (String, SiteIconFetcher.Result).self) { group in
            // A few sites at a time, not one connection per listed site at once.
            var queue = hosts[...]
            for _ in 0..<min(Self.parallelFetches, queue.count) {
                let host = queue.removeFirst()
                group.addTask { (host, await SiteIconFetcher.fetch(host: host)) }
            }
            for await (host, result) in group {
                if let next = queue.popFirst() {
                    group.addTask { (next, await SiteIconFetcher.fetch(host: next)) }
                }
                var entry = Entry(shortName: result.shortName ?? entries[host]?.shortName, iconFile: entries[host]?.iconFile,
                                  fetchedAt: Date())
                if let png = result.png {
                    let file = host + ".png"
                    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    if (try? png.write(to: folder.appendingPathComponent(file), options: .atomic)) != nil {
                        entry.iconFile = file
                        images[host] = nil
                        got += 1
                    }
                }
                entries[host] = entry
            }
        }
        save()
        return got
    }

    private func save() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(entries) { try? data.write(to: indexURL, options: .atomic) }
    }
}

/// One site's icon and short name, read from the site itself.
enum SiteIconFetcher {
    struct Result: Sendable {
        var shortName: String?
        /// The icon as a 128 px PNG.
        var png: Data?
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 20
        config.httpAdditionalHeaders = ["User-Agent": "Hunch (site icon)", "Accept-Language": "en"]
        return URLSession(configuration: config)
    }()

    private static let maxBytes = 2_000_000

    static func fetch(host: String) async -> Result {
        guard let home = URL(string: "https://\(host)/") else { return Result() }
        var result = Result()
        var candidates: [SiteIdentity.IconCandidate] = []
        if let (data, finalURL) = await get(home), let html = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1) {
            let page = SiteIdentity.parsePage(html, base: finalURL)
            candidates = page.icons
            result.shortName = page.shortName
            if let manifestURL = page.manifest, let (mdata, mURL) = await get(manifestURL) {
                let manifest = SiteIdentity.parseManifest(mdata, base: mURL)
                result.shortName = manifest.shortName ?? result.shortName
                candidates += manifest.icons
            }
        }
        for url in SiteIdentity.iconsToTry(candidates, host: host).prefix(5) {
            if let (data, _) = await get(url), let png = await png128(data) {
                result.png = png
                break
            }
        }
        return result
    }

    /// The body, read only up to `maxBytes` (a bigger answer is dropped as soon as it passes the limit).
    private static func get(_ url: URL) async -> (Data, URL)? {
        guard url.scheme == "https", let host = url.host(), SiteIdentity.isPublicHost(host) else { return nil }
        guard let (bytes, response) = try? await session.bytes(from: url),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        if http.expectedContentLength > Int64(maxBytes) { bytes.task.cancel(); return nil }
        var data = Data()
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count > maxBytes { bytes.task.cancel(); return nil }
            }
        } catch { return nil }
        return (data, http.url ?? url)
    }

    /// The image redrawn at 128×128 as PNG; nil when it isn't an image AppKit can read.
    @MainActor
    private static func png128(_ data: Data) -> Data? {
        guard let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
        let side = 128
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }
}
