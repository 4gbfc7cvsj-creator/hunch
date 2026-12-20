// GIF search through KLIPY's Tenor-compatible API (Google closed Tenor's own API in 2026). Only the
// query leaves the Mac: no field text, no user id. The request and parsing are pure; `search` and
// `download` do the network calls on an ephemeral session (no cookies, no disk cache).
import CoreGraphics
import Foundation

/// One GIF in the results.
public struct GIFResult: Sendable, Equatable, Identifiable {
    public var id: String
    /// What the GIF shows (for the picker's accessibility label).
    public var title: String
    /// A small animated GIF for the grid.
    public var previewURL: URL
    /// The GIF that goes in: the full one, or a smaller one when that is too big to paste.
    public var gifURL: URL
    /// Width and height of `gifURL`, when known.
    public var size: CGSize?

    public init(id: String, title: String, previewURL: URL, gifURL: URL, size: CGSize? = nil) {
        self.id = id
        self.title = title
        self.previewURL = previewURL
        self.gifURL = gifURL
        self.size = size
    }
}

/// One batch of results, and the token for the next (nil at the end).
public struct GIFPage: Sendable, Equatable {
    public var results: [GIFResult]
    public var next: String?

    public init(results: [GIFResult], next: String?) {
        self.results = results
        self.next = next
    }
}

public enum KlipyError: Error, Equatable {
    case noKey
    case http(Int)
    case badResponse
    /// The GIF is larger than `KlipyClient.maxDownloadBytes`.
    case tooLarge
}

public enum KlipyClient {
    public static let host = "api.klipy.com"
    /// Results asked for at once: three of the grid's two-row pages, so the next is ready when the
    /// user pages down (a test key allows 100 requests an hour).
    public static let pageSize = 24
    /// Largest GIF pasted as is; bigger ones use the medium size.
    public static let maxPasteBytes = 6_000_000

    /// The search request. `locale` like `en_US`. The content filter is `medium` (KLIPY's levels:
    /// off, low, medium, high), close to a PG-13 rating.
    /// `pos`: the `next` token of the batch before, for the one after it.
    public static func searchURL(key: String, query: String, pos: String? = nil, locale: Locale = .current,
                                 limit: Int = pageSize) -> URL? {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = host
        parts.path = "/v2/search"
        var items = [
            URLQueryItem(name: "key", value: key),
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "contentfilter", value: "medium"),
            URLQueryItem(name: "media_filter", value: "gif,mediumgif,tinygif"),
            URLQueryItem(name: "client_key", value: "hunch"),
        ]
        if let pos, !pos.isEmpty { items.append(URLQueryItem(name: "pos", value: pos)) }
        if let language = locale.language.languageCode?.identifier {
            let region = locale.region?.identifier
            items.append(URLQueryItem(name: "locale", value: region.map { "\(language)_\($0)" } ?? language))
            if let region { items.append(URLQueryItem(name: "country", value: region)) }
        }
        parts.queryItems = items
        return parts.url
    }

    /// The GIFs in a search response (Tenor v2 shape: `results[]` with `media_formats`). Items without
    /// a usable GIF, and ads, are skipped.
    public static func parse(_ data: Data) throws -> [GIFResult] {
        try parsePage(data).results
    }

    /// The results and the token for the batch after them (`next`; empty or missing at the end).
    public static func parsePage(_ data: Data) throws -> GIFPage {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw KlipyError.badResponse
        }
        guard let results = root["results"] as? [[String: Any]] else { throw KlipyError.badResponse }
        let next = (root["next"] as? String) ?? (root["next"] as? NSNumber)?.stringValue
        let found = results.compactMap(result)
        // No results means no more, whatever the token says.
        return GIFPage(results: found, next: found.isEmpty || next?.isEmpty != false || next == "0" ? nil : next)
    }

    static func result(_ item: [String: Any]) -> GIFResult? {
        if let type = item["type"] as? String, type.lowercased() == "ad" { return nil }
        guard let formats = item["media_formats"] as? [String: Any] else { return nil }
        func media(_ name: String) -> (url: URL, size: CGSize?, bytes: Int?)? {
            guard let entry = formats[name] as? [String: Any], let text = entry["url"] as? String,
                  let url = URL(string: text), url.scheme == "https" else { return nil }
            var size: CGSize?
            if let dims = entry["dims"] as? [NSNumber], dims.count == 2 {
                size = CGSize(width: dims[0].doubleValue, height: dims[1].doubleValue)
            }
            return (url, size, (entry["size"] as? NSNumber)?.intValue)
        }
        let full = media("gif"), medium = media("mediumgif"), tiny = media("tinygif")
        // The full GIF when its size is known and fits the paste limit; else medium, unless medium is known
        // to be too big too (then tiny). A size-less medium is still tried: the download's cap stops one
        // that turns out too big.
        let fits: ((url: URL, size: CGSize?, bytes: Int?)?) -> Bool = { m in
            guard let bytes = m?.bytes else { return false }
            return bytes <= maxPasteBytes
        }
        let mediumUsable = medium.map { $0.bytes.map { $0 <= maxPasteBytes } ?? true } ?? false
        let chosen = fits(full) ? full : mediumUsable ? medium : (tiny ?? medium ?? full)
        guard let chosen, let preview = tiny ?? medium ?? full else { return nil }
        let id = (item["id"] as? String) ?? (item["id"] as? NSNumber)?.stringValue ?? chosen.url.absoluteString
        let title = (item["content_description"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? (item["title"] as? String) ?? ""
        return GIFResult(id: id, title: title, previewURL: preview.url, gifURL: chosen.url, size: chosen.size)
    }

    /// A session that keeps nothing: no cookies, no cache on disk.
    public static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        // A whole download (not just a pause in it) ends after this.
        config.timeoutIntervalForResource = 20
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.urlCache = nil
        return URLSession(configuration: config)
    }()

    public static func search(key: String, query: String, pos: String? = nil,
                              locale: Locale = .current) async throws -> GIFPage {
        guard !key.isEmpty else { throw KlipyError.noKey }
        guard let url = searchURL(key: key, query: query, pos: pos, locale: locale) else { throw KlipyError.badResponse }
        let (data, response) = try await session.data(from: url)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw KlipyError.http(http.statusCode)
        }
        return try parsePage(data)
    }

    /// A GIF's bytes (preview or full). Only https URLs from a search result are fetched, and at most
    /// `maxDownloadBytes` (a result that says it's small can still be big): a larger one is refused while
    /// it streams in, never kept whole in memory or pasted.
    public static func download(_ url: URL, maxBytes: Int = maxDownloadBytes,
                                session: URLSession = KlipyClient.session) async throws -> Data {
        guard url.scheme == "https" else { throw KlipyError.badResponse }
        let collector = DownloadCollector(maxBytes: maxBytes)
        // The session's own config (20 s for the whole download) applies; chunks arrive through the delegate.
        let task = session.dataTask(with: url)
        collector.task = task
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                collector.start(task, continuation: continuation)
            }
        } onCancel: {
            task.cancel()
        }
    }

    /// Most bytes a GIF download may be (a little over the paste limit, for results that misstate size).
    public static let maxDownloadBytes = 8_000_000
}

/// Where a picked GIF goes in as an image, and where as its link. Pure.
public enum GIFInsertRules {
    /// Apps whose message fields take a pasted image file (an animated GIF stays animated).
    public static let imageApps: Set<String> = [
        "com.apple.MobileSMS",              // Messages
        "com.apple.mail",                   // Mail
        "com.tinyspeck.slackmacgap",        // Slack
        "com.hnc.Discord",                  // Discord
        "com.microsoft.teams2", "com.microsoft.teams",
        "ru.keepcoder.Telegram", "com.tdesktop.Telegram",
        "net.whatsapp.WhatsApp", "desktop.WhatsApp",
        "org.whispersystems.signal-desktop", // Signal
    ]

    public static func pastesImage(bundleID: String) -> Bool { imageApps.contains(bundleID) }

    /// The pasteboard entries for a GIF file: the file itself (most apps attach it) and its bytes.
    public static func pasteboardEntries(fileURL: URL, data: Data) -> [(type: String, data: Data)] {
        [("public.file-url", Data(fileURL.absoluteString.utf8)), ("com.compuserve.gif", data)]
    }

    /// A file name for the GIF from its search words ("cat-falls.gif"), so the attachment reads well.
    public static func fileName(query: String, id: String) -> String {
        let words = query.lowercased().split { !$0.isLetter && !$0.isNumber }.prefix(4).joined(separator: "-")
        let safeID = id.filter { $0.isLetter || $0.isNumber }.prefix(12)
        return (words.isEmpty ? "gif" : words) + (safeID.isEmpty ? "" : "-\(safeID)") + ".gif"
    }
}

/// Where the KLIPY key comes from: the user's own (Settings) first, then the one release builds carry.
public enum GIFKey {
    /// Info.plist key a release build fills in (scripts/build-app.sh, from a local file never committed).
    public static let infoKey = "HunchKlipyKey"

    public static func resolve(userKey: String?, bundled: String?) -> String? {
        for candidate in [userKey, bundled] {
            if let key = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty,
               !key.hasPrefix("$(") { return key }
        }
        return nil
    }
}


/// Reads a download in the chunks the system hands over, stopping at the cap.
final class DownloadCollector: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let maxBytes: Int
    private var data = Data()
    private var continuation: CheckedContinuation<Data, Error>?
    private let lock = NSLock()
    var task: URLSessionDataTask?

    init(maxBytes: Int) { self.maxBytes = maxBytes }

    func start(_ task: URLSessionDataTask, continuation: CheckedContinuation<Data, Error>) {
        lock.lock(); self.continuation = continuation; lock.unlock()
        task.delegate = self
        task.resume()
    }

    private func finish(_ result: Result<Data, Error>) {
        lock.lock(); let c = continuation; continuation = nil; lock.unlock()
        c?.resume(with: result)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            finish(.failure(KlipyError.http(http.statusCode)))
            completionHandler(.cancel)
        } else if response.expectedContentLength > Int64(maxBytes) {
            finish(.failure(KlipyError.tooLarge))
            completionHandler(.cancel)
        } else {
            if response.expectedContentLength > 0 { data.reserveCapacity(Int(response.expectedContentLength)) }
            completionHandler(.allow)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        data.append(chunk)
        if data.count > maxBytes {
            finish(.failure(KlipyError.tooLarge))
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(.failure(error)) } else { finish(.success(data)) }
    }
}
