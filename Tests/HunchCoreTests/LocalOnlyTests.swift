import Foundation
import Testing
@testable import HunchCore

@Suite struct LocalOnlyTests {
    @Test func onlyTheLocalOverrideCounts() {
        var p = AppPolicy()
        #expect(!LocalOnly.isOn(p))
        #expect(LocalOnly.endpointAllowed(p))
        p.engineOverride = .local
        #expect(LocalOnly.isOn(p))
        #expect(!LocalOnly.endpointAllowed(p))
        // An old command-URL override to the endpoint is not the switch.
        p.engineOverride = .endpoint
        #expect(!LocalOnly.isOn(p))
        #expect(LocalOnly.endpointAllowed(p))
    }

    @Test func switchWritesLocalOrDefault() {
        #expect(LocalOnly.patchValue(on: true) == .local)
        #expect(LocalOnly.patchValue(on: false) == nil)
        var layer = AppPolicyPatch()
        #expect(!LocalOnly.isOn(layer: layer))
        #expect(!LocalOnly.isOn(layer: nil))
        layer.engineOverride = LocalOnly.patchValue(on: true)
        #expect(LocalOnly.isOn(layer: layer))
    }

    /// Direct prompts in a local-only app: only models that keep text on this Mac.
    @Test func directPromptsFollowTheSwitch() throws {
        let online = PromptModel(id: .init(), name: "Online", prefix: "!",
                                 source: .endpoint(EndpointConfig(baseURL: try #require(URL(string: "https://api.example.com/v1")), model: "m", allowNonLoopback: true)))
        let loopback = PromptModel(id: .init(), name: "Server", prefix: "?",
                                   source: .endpoint(EndpointConfig(baseURL: try #require(URL(string: "http://127.0.0.1:8080/v1")), model: "m")))
        var p = AppPolicy()
        p.engineOverride = .local
        #expect(PromptModel.usable([online, loopback], localOnly: LocalOnly.isOn(p)).map(\.name) == ["Server"])
    }
}
