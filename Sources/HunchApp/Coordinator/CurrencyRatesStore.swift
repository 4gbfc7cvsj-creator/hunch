// Exchange rates for currency in unit conversion: fetched from Frankfurter at most once a day
// (only after the user allowed it), kept on disk so offline conversions use the last rates.
import Foundation
import HunchGIF
import HunchMacros

@MainActor
final class CurrencyRatesStore {
    /// After a failed fetch, wait this long before trying again.
    static let retryAfter: TimeInterval = 600

    private(set) var rates: CurrencyRates?
    private let fileURL: URL
    private var fetching: Task<Void, Never>?
    private var lastFailure: Date?
    /// New rates arrived (or a fetch with no rates cached failed): show the macro again.
    var onChange: (() -> Void)?

    init(fileURL: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Hunch/exchange-rates.json")) {
        self.fileURL = fileURL
        if let data = try? Data(contentsOf: fileURL) {
            rates = try? JSONDecoder().decode(CurrencyRates.self, from: data)
        }
    }

    /// Fetches when nothing is cached or the cache is a day old; at most one fetch at a time.
    func refreshIfStale(now: Date = Date()) {
        guard fetching == nil else { return }
        if let rates, !rates.isStale(now: now) { return }
        if let lastFailure, now.timeIntervalSince(lastFailure) < Self.retryAfter { return }
        fetching = Task { [weak self] in
            do {
                let found = try await FrankfurterClient.fetch()
                guard let self else { return }
                let fresh = CurrencyRates(base: found.base, rates: found.rates, date: found.date, fetchedAt: Date())
                self.rates = fresh
                self.lastFailure = nil
                self.save(fresh)
                SuggestionCoordinator.perf("currency rates fetched: \(found.rates.count) (\(found.date))")
            } catch {
                self?.lastFailure = Date()
                SuggestionCoordinator.perf("currency rates fetch failed: \(error)")
            }
            self?.fetching = nil
            self?.onChange?()
        }
    }

    /// No rates and none on the way: a currency query can't be answered.
    var isUnavailable: Bool { rates == nil && fetching == nil && lastFailure != nil }

    private func save(_ rates: CurrencyRates) {
        guard let data = try? JSONEncoder().encode(rates) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}
