import Foundation
import HunchCore
import Testing
@testable import HunchMacros

/// Edge cases of the 1.0.9 online macros (currency, `/syn` and `/ant`, `/map`) not covered in
/// `MacroTests`.

/// Thursday 2026-12-03 15:30 UTC, US English.
private let env: MacroEnvironment = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 15, minute: 30))!
    return MacroEnvironment(now: now, calendar: calendar, locale: Locale(identifier: "en_US"))
}()

private let rates = CurrencyRates(base: "EUR", rates: ["USD": 1.0, "TWD": 32.15, "JPY": 155.2],
                                  date: "2026-12-10", fetchedAt: Date(timeIntervalSince1970: 0))

private func detect(_ before: String, _ settings: MacroSettings = MacroSettings(),
                    rates: CurrencyRates? = nil) -> MacroMatch? {
    var environment = env
    environment.currencyRates = rates
    return MacroDetector.detect(before: before, settings: settings, models: [], environment: environment)
}

private func inserted(_ before: String, _ settings: MacroSettings = MacroSettings()) -> String? {
    guard case .insert(let text, _)? = detect(before, settings)?.action else { return nil }
    return text
}

@Suite struct CurrencyRatesMoreTests {
    @Test func convertsThroughTheBase() throws {
        let r = CurrencyRates(base: "EUR", rates: ["USD": 1.1, "TWD": 35], date: "", fetchedAt: Date())
        #expect(r.convert(1, from: "EUR", to: "USD") == 1.1)
        let twd = try #require(r.convert(110, from: "USD", to: "TWD"))
        #expect(abs(twd - 3500) < 1e-6)
        #expect(r.convert(1, from: "USD", to: "CHF") == nil)
    }

    @Test func zeroRateConvertsToNothing() {
        let r = CurrencyRates(base: "EUR", rates: ["XAU": 0], date: "", fetchedAt: Date())
        #expect(r.convert(1, from: "EUR", to: "XAU") == nil)
    }

    @Test func customMaxAge() {
        let fetched = Date(timeIntervalSince1970: 1_000_000)
        let r = CurrencyRates(base: "EUR", rates: [:], date: "", fetchedAt: fetched)
        #expect(r.isStale(now: fetched.addingTimeInterval(60), maxAge: 60))
        #expect(!r.isStale(now: fetched.addingTimeInterval(60), maxAge: 61))
    }

    @Test func ratesSurviveCoding() throws {
        let back = try JSONDecoder().decode(CurrencyRates.self, from: JSONEncoder().encode(rates))
        #expect(back == rates)
    }
}

@Suite struct MacroCurrencyMoreTests {
    @Test func moreWaysToWriteIt() {
        #expect(MacroCurrency.parse("US$ 100 to eur") == .init(amount: 100, from: "USD", to: "EUR"))
        #expect(MacroCurrency.parse("100 EUROS TO DOLLARS") == .init(amount: 100, from: "EUR", to: "USD"))
        #expect(MacroCurrency.parse("100 hong kong dollars to usd") == .init(amount: 100, from: "HKD", to: "USD"))
        #expect(MacroCurrency.parse("人民幣100 to usd") == .init(amount: 100, from: "CNY", to: "USD"))
        #expect(MacroCurrency.parse("-5 usd to eur") == .init(amount: -5, from: "USD", to: "EUR"))
    }

    @Test func tooLongIsNothing() {
        let long = String(repeating: "1", count: 55) + " usd to twd"
        #expect(MacroCurrency.parse(long) == nil)
    }

    @Test func evaluateNeedsBothRates() {
        #expect(MacroCurrency.evaluate(.init(amount: 100, from: "USD", to: "JPY"), rates: rates) == "¥15,520")
        #expect(MacroCurrency.evaluate(.init(amount: 100, from: "USD", to: "CHF"), rates: rates) == nil)
    }

    @Test func zeroAndTinyNegativeAmounts() {
        #expect(MacroCurrency.format(0, code: "USD") == "$0.00")
        #expect(MacroCurrency.format(-0.001, code: "USD") == "-$0.001")
    }

    @Test func questionAndWaitAreMarkedAsUsingRates() {
        var ask = MacroSettings()
        ask.currencyAllowed = nil
        let question = detect("/100 usd to twd", ask)
        #expect(question?.usesRates == true)
        #expect(question?.display == "  ⇥ allow exchange rates")
        var allowed = MacroSettings()
        allowed.currencyAllowed = true
        let waiting = detect("/100 usd to twd", allowed)
        #expect(waiting?.action == .waitForRates)
        #expect(waiting?.usesRates == true)
    }

    @Test func unitConversionOffTurnsCurrencyOff() {
        var s = MacroSettings()
        s.currencyAllowed = true
        s.setOn(false, for: .units)
        #expect(detect("/100 usd to twd", s.effective(), rates: rates) == nil)
    }

    @Test func plainResultsDontUseRates() {
        #expect(detect("/10 km to mi")?.usesRates == false)
    }
}

@Suite struct MacroWordsMoreTests {
    @Test func antonymsRefusedWithSynonyms() {
        var refused = MacroSettings()
        refused.synonymsAllowed = false
        #expect(detect("/ant happy", refused) == nil)
        #expect(inserted("/an", refused) == nil)
    }

    @Test func allowedShowsTheRelation() {
        var allowed = MacroSettings()
        allowed.synonymsAllowed = true
        #expect(detect("/syn happy", allowed)?.display == "  ⇥ synonyms")
        #expect(detect("/ant happy", allowed)?.display == "  ⇥ antonyms")
        #expect(inserted("/an", allowed) == "/ant ")
    }

    @Test func onlineOffTurnsAllLookupsOff() {
        var s = MacroSettings()
        s.synonymsAllowed = true
        s.setOn(false, for: .online)
        #expect(detect("/syn happy", s.effective()) == nil)
        #expect(inserted("/map paris", s.effective()) == nil)
    }

    @Test func gifRefusedDropsItsCompletion() {
        var s = MacroSettings()
        s.gifsAllowed = false
        #expect(inserted("/gi", s) == nil)
    }

    @Test func keywordQueryEdges() {
        #expect(MacroGIF.query("GIF Cats") == "Cats")             // keyword in any case, search as typed
        #expect(MacroGIF.query("gif   cats  ") == "cats")
        #expect(MacroGIF.query("gif") == nil)
        #expect(MacroGIF.query("gif x") == nil)
        #expect(MacroGIF.query("synonym happy", keyword: "syn") == nil)
        #expect(MacroGIF.query("map x", keyword: "map", minimum: 1) == "x")
    }
}

@Suite struct MacroMapMoreTests {
    @Test func oneLetterPlaceIsEnough() {
        #expect(inserted("/map x") == "X: https://maps.apple.com/?q=x")
    }

    @Test func titleSmallWordsAndSpaces() {
        #expect(MacroMap.title("the hague") == "The Hague")         // first word always gets a capital
        #expect(MacroMap.title("rue de la paix") == "Rue de la Paix")
        #expect(MacroMap.title("  paris  ") == "Paris")
        #expect(MacroMap.title("New york") == "New york")            // any capital typed: kept as typed
    }

    @Test func googleEncodesPlusAndAmpersand() {
        #expect(MacroMap.url("A&W + co", provider: .google)?.absoluteString
                == "https://www.google.com/maps/search/?api=1&query=A%26W%20%2B%20co")
    }

    @Test func emptyPlaceIsNothing() {
        #expect(MacroMap.url("   ", provider: .apple) == nil)
        #expect(MacroMap.text("", provider: .google) == nil)
    }

    @Test func displayNamesTheProvider() {
        #expect(detect("/map paris")?.display == "  → Paris: \(MapProvider.apple.title) link")
        var google = MacroSettings()
        google.mapProvider = .google
        #expect(detect("/map paris", google)?.display == "  → Paris: \(MapProvider.google.title) link")
    }
}
