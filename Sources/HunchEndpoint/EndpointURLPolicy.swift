// Loopback by default; a remote host only when the config allows it, and only over https. Pure.
import Foundation
import HunchCore

public enum EndpointError: Error, Equatable, Sendable {
    case invalidURL
    case unsupportedScheme
    /// A non-loopback host on a config that doesn't allow one.
    case nonLoopbackNotAllowed
    /// Plain http to a non-loopback host is never allowed.
    case insecureRemote
    case http(status: Int)
    case timeout
    case badResponse
    case transport(String)
    /// A hosted service with no API key stored: nothing is sent.
    case missingKey
}

extension EndpointError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidURL: "The endpoint URL is not valid."
        case .unsupportedScheme: "The endpoint URL must use http or https."
        case .nonLoopbackNotAllowed: "Only localhost addresses are allowed here. Pick a provider to use an online model."
        case .insecureRemote: "Remote endpoints must use https."
        case .http(let status): "The endpoint answered with HTTP status \(status)."
        case .timeout: "The endpoint did not answer in time."
        case .badResponse: "The endpoint sent a response that could not be understood."
        case .transport(let message): "Could not reach the endpoint: \(message)"
        case .missingKey: "No API key is stored for this provider. Add one in Performance & Models → Providers."
        }
    }
}

public enum EndpointURLPolicy {
    /// Loopback is exactly: `localhost`, a canonical dotted-quad in 127.0.0.0/8, or `::1`
    /// (also `0:0:0:0:0:0:0:1`, bracketed or not). Everything else is rejected: `*.localhost`,
    /// a trailing dot, short forms such as `127.1`, IPv4-mapped IPv6 (`::ffff:127.0.0.1`), and
    /// any hostname that merely resolves to loopback.
    public static func isLoopbackHost(_ rawHost: String) -> Bool { EndpointHost.isLoopbackHost(rawHost) }

    public static func isLoopback(_ url: URL) -> Bool {
        guard let host = url.host(percentEncoded: false) else { return false }
        return isLoopbackHost(host)
    }

    /// Throws when `url` may not be used. Loopback hosts always may; any other host only with
    /// `allowNonLoopback`, and only over https. (Text sent to a remote host is redacted:
    /// `EndpointCompletionEngine.outbound`.)
    public static func validate(_ url: URL, allowNonLoopback: Bool = false) throws {
        guard let scheme = url.scheme?.lowercased(), let host = url.host(percentEncoded: false), !host.isEmpty else {
            throw EndpointError.invalidURL
        }
        guard scheme == "http" || scheme == "https" else { throw EndpointError.unsupportedScheme }
        // Credentials belong in the Keychain, never in an address that's saved and shown.
        guard url.user == nil, url.password == nil else { throw EndpointError.invalidURL }
        if isLoopbackHost(host) { return }
        guard allowNonLoopback else { throw EndpointError.nonLoopbackNotAllowed }
        guard scheme == "https" else { throw EndpointError.insecureRemote }
    }
}
