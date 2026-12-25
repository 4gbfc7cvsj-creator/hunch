import Foundation
import HunchCore
import Testing
@testable import HunchMacros

/// The intro video's macros scene (`scripts/intro-video/intro.html`) shows results Hunch really gives.
@Suite struct IntroVideoMacrosTests {
    @Test func resultsShownInTheVideo() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let day = try #require(calendar.date(from: DateComponents(year: 2027, month: 5, day: 17, hour: 12)))
        let environment = MacroEnvironment(now: day, calendar: calendar, locale: Locale(identifier: "en_US"))
        func result(_ before: String) -> String? {
            MacroDetector.detect(before: before, settings: MacroSettings(), models: [], environment: environment)?.display
        }
        #expect(result("/186/3") == "  = 62")
        #expect(result("62 each, anytime before /next fri mmmd") == "  → May 21")
    }
}
