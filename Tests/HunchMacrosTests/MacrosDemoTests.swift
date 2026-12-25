import Foundation
import HunchCore
@testable import HunchMacros
import Testing

@Suite struct MacrosDemoTests {
    private var environment: MacroEnvironment {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return MacroEnvironment(now: Date(timeIntervalSince1970: 1_796_299_200), calendar: calendar,
                                locale: Locale(identifier: "en_US"))
    }

    @Test func everyExampleHasTheResultTheTourShows() throws {
        let results = try MacrosDemo.script.map {
            try #require(MacrosDemo.result(of: $0, settings: MacroSettings(), environment: environment)).text
        }
        #expect(results[0] == "64")
        #expect(results[1].hasPrefix("Dec "))
        #expect(results[2].hasSuffix("mi"))
    }

    @Test func aKindsOwnTriggerIsShownEvenWhenTheKindIsOff() throws {
        var settings = MacroSettings()
        settings.setTrigger("=", for: .math)
        settings.setOn(false, for: .math)
        let math = MacrosDemo.script[0]
        #expect(MacrosDemo.typed(math, settings: settings) == "=20% off 80")
        #expect(try #require(MacrosDemo.result(of: math, settings: settings, environment: environment)).text == "64")
    }
}
