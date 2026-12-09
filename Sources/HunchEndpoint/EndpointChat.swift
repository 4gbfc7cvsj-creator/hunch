// Direct prompts on an OpenAI-compatible endpoint: the turns go out as they are. Never logs prompts,
// answers, or keys.
import Foundation
import HunchCore
import Synchronization

public final class EndpointChat: DirectPromptGenerating {
    /// Longest answer, in tokens. A reasoning model's thinking counts against it, and the answer
    /// lives only in the panel (no local memory), so it is generous.
    public static let maxTokens = 16384
    /// The limit tried again after a 400: some models refuse a limit above their own output cap.
    static let fallbackMaxTokens = 4096
    /// Longest wait with nothing arriving (a reasoning model's thinking events count as arriving).
    static let minTimeoutSeconds: Double = 60
    /// Longest answer in all: a long answer streams for a while.
    static let maxTotalSeconds: Double = 600
    /// One session for every chat, Check and model list (a session made per call is never freed).
    static let sharedSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = minTimeoutSeconds
        return URLSession(configuration: configuration, delegate: NoRedirectDelegate(), delegateQueue: nil)
    }()

    let config: EndpointConfig
    private let session: URLSession
    private let keys: any EndpointKeyProviding
    private let active = Mutex<Task<String, any Error>?>(nil)

    public init(config: EndpointConfig, session: URLSession? = nil, keys: any EndpointKeyProviding = KeychainKeyStore()) {
        self.config = config
        self.session = session ?? Self.sharedSession
        self.keys = keys
    }

    public func cancelChats() {
        active.withLock { $0?.cancel() }
    }

    public func chat(_ turns: [ChatTurn], partial: @escaping @Sendable (String) -> Void) async throws -> String {
        try EndpointURLPolicy.validate(config.baseURL, allowNonLoopback: config.allowNonLoopback)
        let task = Task { try await self.run(turns, partial: partial) }
        let previous = active.withLock { slot -> Task<String, any Error>? in
            let old = slot
            slot = task
            return old
        }
        previous?.cancel()
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    func urlRequest(_ turns: [ChatTurn], maxTokens: Int = maxTokens) throws -> URLRequest {
        let timeout = max(config.timeoutSeconds, Self.minTimeoutSeconds)
        var request = URLRequest(url: EndpointRequestBuilder.endpointURL(base: config.baseURL, api: .chatCompletions))
        request.httpMethod = "POST"
        request.httpBody = try EndpointRequestBuilder.chatBody(config: config, turns: turns, maxTokens: maxTokens)
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        if let bearer = try EndpointAuth.bearer(for: config, keys: keys) {
            request.setValue(bearer, forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private func run(_ turns: [ChatTurn], partial: @escaping @Sendable (String) -> Void) async throws -> String {
        do {
            return try await run(turns, maxTokens: Self.maxTokens, partial: partial)
        } catch EndpointError.http(status: 400) {
            // A 400 comes before any text: most likely the model's output cap is below ours.
            try Task.checkCancellation()
            return try await run(turns, maxTokens: Self.fallbackMaxTokens, partial: partial)
        }
    }

    private func run(_ turns: [ChatTurn], maxTokens: Int,
                     partial: @escaping @Sendable (String) -> Void) async throws -> String {
        let request = try urlRequest(turns, maxTokens: maxTokens)
        let session = self.session
        let text = try await IdleDeadline.run(idle: request.timeoutInterval, total: Self.maxTotalSeconds) { touch in
            try await EndpointStream.read(session: session, request: request, cap: Self.maxTokens * 8,
                                          progress: partial, activity: touch)
        }
        try Task.checkCancellation()
        return text
    }
}

/// Reads a streamed chat or completions answer, reporting the text so far.
enum EndpointStream {
    /// Keeps at most this much of a body that isn't an event stream (a server that ignored `stream`).
    static let plainBodyCap = 256 * 1024

    /// `activity` is called for every line that arrives (for an idle deadline). An error event, or a
    /// plain JSON error body, throws; a plain JSON answer is read as the answer; a body with neither
    /// text nor events is `.badResponse`, never an empty answer.
    static func read(session: URLSession, request: URLRequest, cap: Int,
                     progress: @Sendable (String) -> Void,
                     activity: @Sendable () -> Void = {}) async throws -> String {
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request, delegate: NoRedirectDelegate())
        } catch let error as URLError {
            throw EndpointCompletionEngine.map(error)
        }
        guard let http = response as? HTTPURLResponse else { throw EndpointError.badResponse }
        guard (200..<300).contains(http.statusCode) else { throw EndpointError.http(status: http.statusCode) }
        var parser = SSEParser()
        var accumulated = ""
        var pending = Data()
        var raw = Data()
        var sawEvent = false
        func consume(_ events: [SSEEvent]) throws -> Bool {
            for event in events {
                if event.isDone { return true }
                sawEvent = true
                if let failure = EndpointRequestBuilder.streamError(fromEventData: event.data) { throw failure }
                guard let piece = EndpointRequestBuilder.delta(fromEventData: event.data) else { continue }
                accumulated += piece
                if accumulated.count > cap { accumulated = String(accumulated.prefix(cap)); return true }
                progress(accumulated)
            }
            return false
        }
        do {
            var finished = false
            for try await byte in bytes {
                pending.append(byte)
                if byte == 0x0A {
                    activity()
                    if !sawEvent, raw.count < plainBodyCap { raw.append(pending) }
                    finished = try consume(parser.feed(pending))
                    pending.removeAll(keepingCapacity: true)
                    if finished { break }
                }
            }
            if !finished, !pending.isEmpty {
                if !sawEvent, raw.count < plainBodyCap { raw.append(pending) }
                finished = try consume(parser.feed(pending))
            }
            if !finished { _ = try consume(parser.feed(Data("\n\n".utf8))) }
        } catch let error as URLError {
            throw EndpointCompletionEngine.map(error)
        }
        try Task.checkCancellation()
        if !sawEvent {
            // Not an event stream: a plain JSON answer or error, or nothing usable.
            let body = String(decoding: raw, as: UTF8.self)
            if let failure = EndpointRequestBuilder.streamError(fromEventData: body) { throw failure }
            guard let text = EndpointRequestBuilder.delta(fromEventData: body) else { throw EndpointError.badResponse }
            let answer = String(text.prefix(cap))
            progress(answer)
            return answer
        }
        return accumulated
    }
}

/// The models a server lists (`GET <base>/models`), for the model picker in Settings.
public enum EndpointModelList {
    public static func fetch(baseURL: URL, provider: EndpointProvider?, key: String?,
                             session: URLSession? = nil) async throws -> [String] {
        try EndpointURLPolicy.validate(baseURL, allowNonLoopback: true)
        let url = baseURL.appendingPathComponent("models")
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        if let key {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            if provider == .anthropic {
                // Anthropic's own model list wants its own headers.
                request.setValue(key, forHTTPHeaderField: "x-api-key")
                request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            }
        }
        let session = session ?? EndpointChat.sharedSession
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            throw EndpointCompletionEngine.map(error)
        }
        guard let http = response as? HTTPURLResponse else { throw EndpointError.badResponse }
        guard (200..<300).contains(http.statusCode) else { throw EndpointError.http(status: http.statusCode) }
        return parse(data)
    }

    /// Model ids from an OpenAI-style (`data: [{id}]`) or Ollama-style (`models: [{name}]`) list, sorted.
    static func parse(_ data: Data) -> [String] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        let items = (root["data"] as? [[String: Any]]) ?? (root["models"] as? [[String: Any]]) ?? []
        let ids = items.compactMap { ($0["id"] as? String) ?? ($0["name"] as? String) }
            .map { $0.hasPrefix("models/") ? String($0.dropFirst("models/".count)) : $0 }
        return Array(Set(ids)).sorted()
    }
}
