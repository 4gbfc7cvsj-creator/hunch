import Foundation
import Synchronization
import Testing
@testable import HunchEndpoint
import HunchCore

@Suite struct EndpointChatTests {
    private func chat(id: String, provider: EndpointProvider? = nil, key: String? = "sk-test") -> EndpointChat {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [StubProtocol.self]
        let config = EndpointConfig(baseURL: URL(string: "http://127.0.0.1:11434/\(id)/v1")!, model: "chat-model",
                                    api: .chatCompletions, keychainAccount: "acct", provider: provider)
        return EndpointChat(config: config, session: URLSession(configuration: cfg), keys: FixedKey(key: key))
    }

    @Test func sendsTheTurnsAsTheyAreAndStreams() async throws {
        let id = "c-" + UUID().uuidString
        stubState.behaviors.withLock { $0[id] = StubBehavior(chunks: sse(["Bonjour", " le monde"], chat: true)) }
        let partials = Mutex<[String]>([])
        let turns = [ChatTurn(.user, "translate hello world"), ChatTurn(.assistant, "Bonjour le monde"),
                     ChatTurn(.user, "now in French again")]
        let answer = try await chat(id: id).chat(turns) { p in partials.withLock { $0.append(p) } }
        #expect(answer == "Bonjour le monde")
        #expect(partials.withLock { $0 } == ["Bonjour", "Bonjour le monde"])
        let body = try JSONSerialization.jsonObject(with: stubState.bodies.withLock { $0[id] }!) as! [String: Any]
        let messages = body["messages"] as! [[String: String]]
        #expect(messages == [["role": "user", "content": "translate hello world"],
                             ["role": "assistant", "content": "Bonjour le monde"],
                             ["role": "user", "content": "now in French again"]])
        // Nothing added: no system prompt, no sampling settings, no stops.
        #expect(body["temperature"] == nil)
        #expect(body["stop"] == nil)
        #expect(body["max_tokens"] as? Int == EndpointChat.maxTokens)
        #expect(stubState.headers.withLock { $0[id] }?["Authorization"] == "Bearer sk-test")
    }

    @Test func a400IsTriedAgainWithTheSmallerLimit() async {
        let id = "c-" + UUID().uuidString
        stubState.behaviors.withLock { $0[id] = StubBehavior(status: 400) }
        await #expect(throws: EndpointError.http(status: 400)) {
            _ = try await chat(id: id).chat([ChatTurn(.user, "hi")]) { _ in }
        }
        // The last request sent is the retry, with the smaller limit.
        let body = try? JSONSerialization.jsonObject(with: stubState.bodies.withLock { $0[id] }!) as? [String: Any]
        #expect(body?["max_tokens"] as? Int == EndpointChat.fallbackMaxTokens)
    }

    @Test func hostedServiceWithoutAKeySendsNothing() async {
        let id = "c-" + UUID().uuidString
        stubState.behaviors.withLock { $0[id] = StubBehavior(chunks: sse(["x"], chat: true)) }
        await #expect(throws: EndpointError.missingKey) {
            _ = try await chat(id: id, provider: .openAI, key: nil).chat([ChatTurn(.user, "hi")]) { _ in }
        }
        #expect(stubState.bodies.withLock { $0[id] } == nil)
    }

    // MARK: review S7, S8, N12 (crunch job 64)

    @Test func anErrorInsideA200StreamIsAnError() async {
        let id = "c-" + UUID().uuidString
        let event = Data("data: {\"error\":{\"message\":\"Rate limit\",\"code\":429}}\n\n".utf8)
        stubState.behaviors.withLock { $0[id] = StubBehavior(chunks: [event]) }
        await #expect(throws: EndpointError.http(status: 429)) {
            _ = try await chat(id: id).chat([ChatTurn(.user, "hi")]) { _ in }
        }
        let id2 = "c-" + UUID().uuidString
        let plain = Data("{\"error\":\"model not found\"}".utf8)
        stubState.behaviors.withLock { $0[id2] = StubBehavior(chunks: [plain]) }
        await #expect(throws: EndpointError.badResponse) {
            _ = try await chat(id: id2).chat([ChatTurn(.user, "hi")]) { _ in }
        }
    }

    @Test func aPlainJSONAnswerIsReadAndGarbageIsAnError() async throws {
        let id = "c-" + UUID().uuidString
        let plain = Data("{\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"Hello there\"}}]}".utf8)
        stubState.behaviors.withLock { $0[id] = StubBehavior(chunks: [plain]) }
        #expect(try await chat(id: id).chat([ChatTurn(.user, "hi")]) { _ in } == "Hello there")
        let id2 = "c-" + UUID().uuidString
        stubState.behaviors.withLock { $0[id2] = StubBehavior(chunks: [Data("<html>oops</html>".utf8)]) }
        await #expect(throws: EndpointError.badResponse) {
            _ = try await chat(id: id2).chat([ChatTurn(.user, "hi")]) { _ in }
        }
    }

    @Test func modelListRefusesRedirects() async {
        let id = "c-" + UUID().uuidString
        stubState.behaviors.withLock { $0[id] = StubBehavior(status: 307) }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [StubProtocol.self]
        await #expect(throws: EndpointError.http(status: 307)) {
            _ = try await EndpointModelList.fetch(baseURL: URL(string: "http://127.0.0.1:11434/\(id)/v1")!,
                                                  provider: nil, key: "k", session: URLSession(configuration: cfg))
        }
    }

    @Test func idleDeadlineRestartsOnActivityAndCapsTheTotal() async throws {
        // Activity every 50 ms keeps a 150 ms idle deadline from firing over 400 ms.
        let value = try await IdleDeadline.run(idle: 0.15, total: 5) { touch in
            for _ in 0..<8 { try await Task.sleep(for: .milliseconds(50)); touch() }
            return 7
        }
        #expect(value == 7)
        // Nothing arrives: idle fires.
        await #expect(throws: EndpointError.timeout) {
            _ = try await IdleDeadline.run(idle: 0.1, total: 5) { _ in try await Task.sleep(for: .seconds(5)); return 1 }
        }
        // Always active, but past the cap.
        await #expect(throws: EndpointError.timeout) {
            _ = try await IdleDeadline.run(idle: 0.15, total: 0.3) { touch in
                while true { try await Task.sleep(for: .milliseconds(30)); touch() }
            }
        }
    }

    @Test func openAIGetsItsTokenField() throws {
        let config = EndpointConfig(baseURL: URL(string: "https://api.openai.com/v1")!, model: "m",
                                    api: .chatCompletions, allowNonLoopback: true, provider: .openAI)
        let data = try EndpointRequestBuilder.chatBody(config: config, turns: [ChatTurn(.user, "hi")], maxTokens: 9)
        let body = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        #expect(body["max_completion_tokens"] as? Int == 9)
        #expect(body["max_tokens"] == nil)
    }

    @Test func httpErrorsSurface() async {
        let id = "c-" + UUID().uuidString
        stubState.behaviors.withLock { $0[id] = StubBehavior(status: 401) }
        await #expect(throws: EndpointError.http(status: 401)) {
            _ = try await chat(id: id).chat([ChatTurn(.user, "hi")]) { _ in }
        }
    }

    @Test func remoteWithoutPermissionIsRefused() async {
        let config = EndpointConfig(baseURL: URL(string: "https://api.example.com/v1")!, model: "m",
                                    api: .chatCompletions, allowNonLoopback: false)
        await #expect(throws: EndpointError.nonLoopbackNotAllowed) {
            _ = try await EndpointChat(config: config, keys: FixedKey(key: nil)).chat([ChatTurn(.user, "hi")]) { _ in }
        }
    }

    @Test func parsesModelLists() {
        let openAI = Data(#"{"data":[{"id":"b-model"},{"id":"a-model"}]}"#.utf8)
        #expect(EndpointModelList.parse(openAI) == ["a-model", "b-model"])
        let gemini = Data(#"{"data":[{"id":"models/gemini-x"}]}"#.utf8)
        #expect(EndpointModelList.parse(gemini) == ["gemini-x"])
        let ollama = Data(#"{"models":[{"name":"llama3"}]}"#.utf8)
        #expect(EndpointModelList.parse(ollama) == ["llama3"])
        #expect(EndpointModelList.parse(Data("nope".utf8)).isEmpty)
    }

    @Test func presetsAreHTTPSAndAllowed() throws {
        for provider in EndpointProvider.allCases where provider != .custom {
            let url = try #require(provider.baseURL)
            #expect(url.scheme == "https")
            #expect(throws: Never.self) { try EndpointURLPolicy.validate(url, allowNonLoopback: true) }
            #expect(provider.keychainAccount != nil)
        }
    }
}
