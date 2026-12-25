import Foundation
import HunchCore
import Testing
@testable import HunchMacros

// The many ways people write the same date, conversion or sum (docs/features/macro-natural-queries-results-20261221.md).

/// Thursday 2026-12-03 15:30 UTC, US English.
private let env: MacroEnvironment = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 15, minute: 30))!
    return MacroEnvironment(now: now, calendar: calendar, locale: Locale(identifier: "en_US"))
}()

private func inserted(_ before: String) -> String? {
    guard case .insert(let text, _)? = MacroDetector.detect(before: before, settings: MacroSettings(), models: [],
                                                            environment: env)?.action else { return nil }
    return text.replacingOccurrences(of: "\u{202F}", with: " ")
}

private func spoken(_ said: String) -> String? {
    guard case .insert(let text, _)? = VoiceMacro.detect(said, settings: MacroSettings(), models: [],
                                                         environment: env)?.action else { return nil }
    return text.replacingOccurrences(of: "\u{202F}", with: " ")
}

@Suite struct NaturalMacroTests {
    @Test(arguments: [
        ("in 3 days", "Dec 6, 2026"), ("in a week", "Dec 10, 2026"), ("2 weeks from now", "Dec 17, 2026"),
        ("3 days ago", "Nov 30, 2026"), ("next week", "Dec 10, 2026"), ("last month", "Nov 3, 2026"),
        ("day after tomorrow", "Dec 5, 2026"), ("eom", "Dec 31, 2026"), ("dec 25", "Dec 25, 2026"),
        ("25th december", "Dec 25, 2026"), ("dec 2", "Dec 2, 2027"), ("feb 29", "Feb 29, 2028"),
        ("jan 5 2030", "Jan 5, 2030"), ("in 2 hours", "5:30 PM"), ("+30min", "4:00 PM"),
        ("in 3 days iso", "2026-12-06"),
    ])
    func dates(_ query: String, _ want: String) { #expect(inserted("/" + query) == want) }

    @Test(arguments: [
        ("1,000 km to mi", "621.37 mi"), ("1/2 cup to ml", "120 ml"), ("5'10\" to cm", "177.8 cm"),
        ("5ft10 in cm", "177.8 cm"), ("5 lb 3 oz to kg", "2.35 kg"), ("48 hours to days", "2 days"),
        ("24 h to days", "1 day"), ("30 mpg to l/100km", "7.84 L/100 km"), ("10 km = mi", "6.21 mi"),
        ("10 km as mi", "6.21 mi"), ("10 in in cm", "25.4 cm"), (".5 mi to km", "0.804672 km"),
    ])
    func units(_ query: String, _ want: String) { #expect(inserted("/" + query) == want) }

    @Test(arguments: [
        ("20% off 80", "64"), ("$80/4", "20"), ("sqrt 16", "4"), ("2**3", "8"), ("5k*3", "15000"),
        ("2(3+4)", "14"), ("17 mod 5", "2"),
    ])
    func math(_ query: String, _ want: String) { #expect(inserted("/" + query) == want) }

    @Test(arguments: [
        "feb 30", "jun 31", "may", "may day", "in", "ago", "in 3", "mon 3", "5k", "$5", "pi", "50% off", "sqrt",
        "5 oz 3 lb to kg", "5 km 3 kg to m", "20 c 5 c to f", "3 mod 0", "models",
    ])
    func ordinaryTextIsLeftAlone(_ query: String) { #expect(inserted("/" + query) == nil) }

    @Test func currencyAmounts() {
        let big = MacroCurrency.parse("10k usd to eur")
        #expect(big?.amount == 10_000 && big?.from == "USD" && big?.to == "EUR")
        #expect(MacroCurrency.parse("$1.5m to eur")?.amount == 1_500_000)
        #expect(MacroCurrency.parse("100 bucks to euros")?.from == "USD")
        #expect(MacroCurrency.parse("usd to eur")?.amount == 1)
        #expect(MacroCurrency.parse("all to top") == nil)   // both are currency codes
        #expect(MacroCurrency.parse("try to add") == nil)
    }

    @Test func spokenNumberWords() {
        #expect(spoken("Date in three days.") == "Dec 6, 2026")
        #expect(spoken("Calculate twenty-five times two.") == "50")
        #expect(spoken("Calculate one hundred and five plus twenty five") == "130")
        #expect(spoken("Calculate twenty percent off eighty") == "64")
        #expect(spoken("Calculate the square root of sixteen") == "4")
        #expect(spoken("Convert two point five miles to km") == "4.02 km")
        #expect(VoiceMacro.spokenNumbers("next friday") == "next friday")
        #expect(VoiceMacro.spokenNumbers("five and six") == "5 and 6")
        #expect(VoiceMacro.spokenNumbers("two three") == "two three")   // not 203
        #expect(VoiceMacro.spokenNumbers("nineteen ninety nine") == "1999")
        #expect(VoiceMacro.spokenNumbers("five thousand two hundred and twenty one") == "5221")
    }
}
