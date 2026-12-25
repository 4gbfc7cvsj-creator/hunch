import Foundation
import Synchronization

/// Loading saved data so that one damaged record costs only that record, and the next save can't destroy
/// what couldn't be read: the file is first copied next to itself (`<name>.unreadable-<date>.<ext>`).
public enum SafeLoad {
    /// The value in the JSON file at `url`, or nil when there is none or nothing in it can be read.
    /// Records inside a `LenientArray` or `LenientDictionary` that can't be read are left out.
    public static func json<T: Decodable>(_ type: T.Type, at url: URL, decoder: JSONDecoder = JSONDecoder()) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let (value, skipped) = decode(type, from: data, decoder: decoder)
        if value == nil || skipped > 0 { keepCopy(of: data, from: url) }
        return value
    }

    /// `skipped`: records left out.
    public static func decode<T: Decodable>(_ type: T.Type, from data: Data,
                                            decoder: JSONDecoder = JSONDecoder()) -> (value: T?, skipped: Int) {
        let skipped = SkippedRecords()
        decoder.userInfo[.skippedRecords] = skipped
        let value = try? decoder.decode(type, from: data)
        return (value, skipped.count)
    }

    public static func copyURL(for url: URL, at date: Date = Date()) -> URL {
        let stamp = ISO8601DateFormatter().string(from: date).replacingOccurrences(of: ":", with: "-")
        return url.deletingLastPathComponent().appendingPathComponent(copyPrefix(url) + stamp + "." + url.pathExtension)
    }

    /// Keeps `data` beside `url`, readable by the user only. The same content is kept once.
    public static func keepCopy(of data: Data, from url: URL) {
        guard !copies(of: url).contains(where: { (try? Data(contentsOf: $0)) == data }) else { return }
        try? PrivateFile.write(data, to: copyURL(for: url))
    }

    /// Deletes the kept copies: deleting learned data must leave nothing behind.
    public static func removeCopies(of url: URL) throws {
        for copy in copies(of: url) { try FileManager.default.removeItem(at: copy) }
    }

    static func copies(of url: URL) -> [URL] {
        let dir = url.deletingLastPathComponent()
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.hasPrefix(copyPrefix(url)) }.map { dir.appendingPathComponent($0) }
    }

    private static func copyPrefix(_ url: URL) -> String {
        url.deletingPathExtension().lastPathComponent + ".unreadable-"
    }
}

/// Counts the records a decode left out.
final class SkippedRecords: Sendable {
    private let value = Mutex(0)
    var count: Int { value.withLock { $0 } }
    func add() { value.withLock { $0 += 1 } }
}

extension CodingUserInfoKey {
    static let skippedRecords = CodingUserInfoKey(rawValue: "Hunch.skippedRecords")!
}

private func noteSkipped(_ decoder: Decoder) {
    (decoder.userInfo[.skippedRecords] as? SkippedRecords)?.add()
}

/// One record: nil when it can't be read.
private struct Lenient<Value: Decodable>: Decodable {
    let value: Value?
    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
        if value == nil { noteSkipped(decoder) }
    }
}

/// An array read one element at a time; those that can't be read are left out.
public struct LenientArray<Element: Decodable>: Decodable {
    public let values: [Element]
    public init(from decoder: Decoder) throws {
        values = try decoder.singleValueContainer().decode([Lenient<Element>].self).compactMap(\.value)
    }
}

/// A dictionary read one value at a time; those that can't be read are left out.
public struct LenientDictionary<Value: Decodable>: Decodable {
    public let values: [String: Value]
    public init(from decoder: Decoder) throws {
        values = try decoder.singleValueContainer().decode([String: Lenient<Value>].self).compactMapValues(\.value)
    }
}

extension KeyedDecodingContainer {
    /// A part of a saved file: nil when missing, or when it can't be read (then counted as skipped).
    public func part<T: Decodable>(_ type: T.Type, forKey key: Key, in decoder: Decoder) -> T? {
        do { return try decodeIfPresent(type, forKey: key) } catch {
            noteSkipped(decoder)
            return nil
        }
    }
}
