import Foundation
import OpCore
import OpNetwork

/// A model server the user added on their own network (docs/design/network-model-provider.md).
/// Stored as settings rows by the apps; the API key lives in the platform's secret store and is
/// passed in only when a provider is made.
public struct ModelEndpoint: Sendable, Hashable, Codable {
    /// Stable id, used in the network policy (`.modelEndpoint(id:)`) and the activity log.
    public var id: String
    /// The user's name for it ("NAS").
    public var name: String
    /// The OpenAI-compatible base URL, ending before `/chat/completions` (for example
    /// `http://192.168.1.20:8080/v1`).
    public var baseURL: URL
    /// The model name the server lists in `/models`.
    public var model: String
    /// Seconds to wait for one generation.
    public var timeoutSeconds: Double
    /// Context size reported by the server or entered by the user.
    public var contextTokens: Int?
    public var allowTailscale: Bool

    public static let defaultTimeout: Double = 300

    public init(id: String, name: String, baseURL: URL, model: String, timeoutSeconds: Double = ModelEndpoint.defaultTimeout,
                contextTokens: Int? = nil, allowTailscale: Bool = false) {
        self.id = id; self.name = name; self.baseURL = baseURL; self.model = model
        self.timeoutSeconds = timeoutSeconds; self.contextTokens = contextTokens; self.allowTailscale = allowTailscale
    }

    /// True for `http://` endpoints: Settings shows "Not encrypted".
    public var isEncrypted: Bool { baseURL.scheme?.lowercased() == "https" }

    /// The policy rule for this endpoint. `contentConsent` is true only once the user has agreed,
    /// when adding the endpoint, that tasks run with it send their text there.
    public func rule(contentConsent: Bool) -> ModelEndpointRule? {
        ModelEndpointRule(baseURL: baseURL, allowTailscale: allowTailscale, contentConsent: contentConsent)
    }

    /// `base` + path, keeping the base's own path (`/v1`).
    func url(_ path: String) -> URL {
        var s = baseURL.absoluteString
        while s.hasSuffix("/") { s.removeLast() }
        return URL(string: s + "/" + path)!
    }

    /// The server root (the base without a trailing `/v1`), for server-specific routes such as
    /// llama.cpp's `/props` and Ollama's `/api/version`.
    func rootURL(_ path: String) -> URL {
        var s = baseURL.absoluteString
        while s.hasSuffix("/") { s.removeLast() }
        if s.hasSuffix("/v1") { s.removeLast(3) }
        return URL(string: s + "/" + path)!
    }

    /// Checks a base URL the user typed: http(s), a host, no credentials, no query. An IP literal
    /// must be private here already; names are checked when they are used.
    public static func validate(baseURL text: String, allowTailscale: Bool = false) -> Result<URL, EndpointURLProblem> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased() else { return .failure(.notAURL) }
        guard scheme == "http" || scheme == "https" else { return .failure(.scheme) }
        guard let host = url.host, !host.isEmpty else { return .failure(.notAURL) }
        if url.user != nil || url.password != nil { return .failure(.credentials) }
        if url.query != nil || url.fragment != nil { return .failure(.query) }
        let bare = PrivateAddress.bare(host)
        if PrivateAddress.isLiteral(bare) && !PrivateAddress.isPrivate(bare, allowTailscale: allowTailscale) {
            return .failure(.publicAddress)
        }
        return .success(url)
    }
}

public enum EndpointURLProblem: Error, Sendable, Hashable, CustomStringConvertible {
    case notAURL, scheme, credentials, query, publicAddress

    public var description: String {
        switch self {
        case .notAURL: "Enter an address such as http://192.168.1.20:8080/v1."
        case .scheme: "The address must start with http:// or https://."
        case .credentials: "Put the API key in its own field, not in the address."
        case .query: "The address can't contain ? or #."
        case .publicAddress: "Only addresses on your own network can be used."
        }
    }
}
