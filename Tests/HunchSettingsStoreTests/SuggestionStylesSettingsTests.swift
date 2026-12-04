import Foundation
import HunchCore
import Testing
@testable import HunchSettingsStore

@Test func settingsFilesWithoutStylesGetTheBuiltIns() throws {
    let data = try JSONEncoder().encode(HunchSettings())
    var dict = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    dict.removeValue(forKey: "suggestionStyles")
    let decoded = try #require(JSONSettingsStore.decodeTolerant(JSONSerialization.data(withJSONObject: dict)))
    #expect(decoded.suggestionStyles == SuggestionStyle.builtIns)
}

@Test func uneditedConciseAndDetailedAreDroppedEditedOnesStay() throws {
    var settings = HunchSettings()
    var concise = try #require(SuggestionStyle.retiredBuiltIns.first { $0.id == "concise" })
    concise.enabled = false  // off but unedited: still goes
    var detailed = try #require(SuggestionStyle.retiredBuiltIns.first { $0.id == "detailed" })
    settings.suggestionStyles = SuggestionStyle.builtIns + [concise, detailed]
    var decoded = try #require(JSONSettingsStore.decodeTolerant(JSONSettingsStore.encode(settings)))
    #expect(decoded.suggestionStyles == SuggestionStyle.builtIns)

    detailed.instructions += " Mention dates."
    let mine = SuggestionStyle(id: "concise", name: "Short", instructions: "Be brief.")
    settings.suggestionStyles = SuggestionStyle.builtIns + [mine, detailed]
    decoded = try #require(JSONSettingsStore.decodeTolerant(JSONSettingsStore.encode(settings)))
    #expect(decoded.suggestionStyles == SuggestionStyle.builtIns + [mine, detailed])
}
