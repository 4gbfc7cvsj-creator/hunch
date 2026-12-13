// The other online macros' services, both without API keys: Datamuse for synonyms and antonyms
// (`/syn happy`), Frankfurter for exchange rates (currency in unit conversion). Only the word, or
// nothing at all (rates), leaves the Mac. Requests and parsing are pure; the fetches use KLIPY's
// ephemeral session (no cookies, no disk cache).
import Foundation

public enum LookupError: Error, Equatable {
    case http(Int)
    case badResponse
}

public enum DatamuseClient {
    public static let host = "api.datamuse.com"
    /// Words asked for at once.
    public static let limit = 40

    /// `antonyms` false: synonyms.
    public static func url(word: String, antonyms: Bool, limit: Int = limit) -> URL? {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = host
        parts.path = "/words"
        parts.queryItems = [URLQueryItem(name: antonyms ? "rel_ant" : "rel_syn", value: word.lowercased()),
                            URLQueryItem(name: "max", value: String(limit))]
        return parts.url
    }

    /// The words in a response (`[{"word": "glad", "score": 123}, …]`), best first, each once.
    public static func parse(_ data: Data) throws -> [String] {
        guard let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw LookupError.badResponse
        }
        var seen = Set<String>()
        return items.compactMap { $0["word"] as? String }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    public static func words(for word: String, antonyms: Bool) async throws -> [String] {
        guard let url = url(word: word, antonyms: antonyms) else { throw LookupError.badResponse }
        let (data, response) = try await KlipyClient.session.data(from: url)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw LookupError.http(http.statusCode)
        }
        return try parse(data)
    }

    /// A result in the typed word's case: "Happy" gets "Glad", "HAPPY" gets "GLAD".
    public static func matchCase(_ result: String, to typed: String) -> String {
        let letters = typed.filter(\.isLetter)
        guard let first = letters.first else { return result }
        if letters.count > 1, letters == letters.uppercased(), letters != letters.lowercased() {
            return result.uppercased()
        }
        if first.isUppercase { return result.prefix(1).uppercased() + result.dropFirst() }
        return result
    }
}

public enum FrankfurterClient {
    /// Every currency against the euro, from central banks (v2 covers far more than the ECB's v1 list,
    /// TWD included).
    public static let url = URL(string: "https://api.frankfurter.dev/v2/rates?base=EUR")!

    /// `[{"date": "2026-12-10", "base": "EUR", "quote": "USD", "rate": 1.0855}, …]` → base, rates and
    /// the newest date among them.
    public static func parse(_ data: Data) throws -> (base: String, rates: [String: Double], date: String) {
        guard let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw LookupError.badResponse
        }
        var rates: [String: Double] = [:]
        var base = "EUR", date = ""
        for item in items {
            guard let quote = item["quote"] as? String, let rate = (item["rate"] as? NSNumber)?.doubleValue,
                  rate > 0, rate.isFinite else { continue }
            rates[quote.uppercased()] = rate
            if let b = item["base"] as? String { base = b.uppercased() }
            if let d = item["date"] as? String, d > date { date = d }
        }
        guard !rates.isEmpty else { throw LookupError.badResponse }
        return (base, rates, date)
    }

    public static func fetch() async throws -> (base: String, rates: [String: Double], date: String) {
        let (data, response) = try await KlipyClient.session.data(from: url)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw LookupError.http(http.statusCode)
        }
        return try parse(data)
    }
}
