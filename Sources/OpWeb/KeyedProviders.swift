import Foundation
import OpCore
import OpNetwork
#if canImport(Security)
import Security
#endif

/// Where the user's own search API keys live. On macOS that is the Keychain; keys are never
/// written to settings files, logs or receipts.
public protocol ProviderKeyStore: Sendable {
    func key(for providerId: String) -> String?
    func setKey(_ key: String?, for providerId: String) throws
}

public final class MemoryKeyStore: ProviderKeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [String: String]
    public init(_ keys: [String: String] = [:]) { self.keys = keys }
    public func key(for providerId: String) -> String? { lock.withLock { keys[providerId] } }
    public func setKey(_ key: String?, for providerId: String) throws { lock.withLock { keys[providerId] = key } }
}

#if canImport(Security)
public struct KeychainError: Error, Sendable, Hashable { public var status: Int32 }

/// Generic-password items, service "app.sevo.op.web-lookup" by default (the network model
/// provider uses its own service), account = provider id, readable only after first unlock on
/// this device (not synced to iCloud).
public struct KeychainKeyStore: ProviderKeyStore {
    public static let service = "app.sevo.op.web-lookup"
    public let service: String
    public init(service: String = KeychainKeyStore.service) { self.service = service }

    func query(_ providerId: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: providerId]
    }

    public func key(for providerId: String) -> String? {
        var q = query(providerId)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func setKey(_ key: String?, for providerId: String) throws {
        SecItemDelete(query(providerId) as CFDictionary)
        guard let key, !key.isEmpty else { return }
        var q = query(providerId)
        q[kSecValueData as String] = Data(key.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }
}
#endif

enum WebText {
    /// Removes markup some providers put in snippets and decodes the common entities.
    static func plain(_ html: String) -> String {
        var s = html.replacingOccurrences(of: "<[^>]{0,200}>", with: "", options: .regularExpression)
        for (entity, char) in [("&quot;", "\""), ("&#39;", "'"), ("&#x27;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "), ("&amp;", "&")] {
            s = s.replacingOccurrences(of: entity, with: char)
        }
        return s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func check(_ response: NetworkResponse) throws {
        if response.status == 429 { throw WebLookupError.rateLimited }
        if response.status == 401 || response.status == 403 { throw WebLookupError.keyRejected }
        guard response.status == 200 else { throw WebLookupError.badStatus(response.status) }
    }

    static func result(title: String, url: String, snippet: String?) -> WebResult? {
        guard let u = URL(string: url), u.scheme == "https" || u.scheme == "http", let host = u.host else { return nil }
        return WebResult(title: plain(title), url: url, source: host,
                         snippet: WikipediaProvider.cut(plain(snippet ?? ""), to: WikipediaProvider.snippetLimit).text)
    }
}

/// Brave Search API with the user's own key (usage-based billing on their Brave account).
/// Snippets only: result pages live on arbitrary sites outside the provider allowlist, so
/// `web.read` does not follow them.
public struct BraveProvider: WebSearchProvider {
    public let keys: any ProviderKeyStore
    public init(keys: any ProviderKeyStore) { self.keys = keys }

    public var id: String { "brave" }
    public var displayName: String { "Brave Search" }
    public var domains: [String] { ["api.search.brave.com"] }
    public var hasCredentials: Bool { !(keys.key(for: id) ?? "").isEmpty }

    public func searchURL(_ query: String, limit: Int) -> URL {
        var c = URLComponents(string: "https://api.search.brave.com/res/v1/web/search")!
        c.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "count", value: String(limit)),
                        URLQueryItem(name: "text_decorations", value: "false"), URLQueryItem(name: "safesearch", value: "moderate")]
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return c.url!
    }

    struct Answer: Decodable {
        struct Web: Decodable { var results: [Item]? }
        struct Item: Decodable { var title: String; var url: String; var description: String? }
        var web: Web?
    }

    public var requestHost: String { "api.search.brave.com" }

    public func search(_ query: String, limit: Int, gate: NetworkGate, initiator: Initiator, disclosureId: String?) async throws -> [WebResult] {
        guard let key = keys.key(for: id), !key.isEmpty else { throw WebLookupError.missingKey(id) }
        let request = searchRequest(searchURL(query, limit: limit), initiator: initiator, purpose: "Search the web (Brave)",
                                    headers: ["X-Subscription-Token": key, "Accept": "application/json"],
                                    query: query, disclosureId: disclosureId)
        let response = try await gate.send(request)
        try WebText.check(response)
        guard let answer = try? JSONDecoder().decode(Answer.self, from: response.body) else { throw WebLookupError.unreadableResponse }
        return (answer.web?.results ?? []).prefix(limit).compactMap { WebText.result(title: $0.title, url: $0.url, snippet: $0.description) }
    }

    public func canRead(_ url: URL) -> Bool { false }
    public func read(_ url: URL, gate: NetworkGate, initiator: Initiator) async throws -> WebPage {
        throw WebLookupError.urlNotFromResults(url.absoluteString)
    }
}

/// Kagi Search API v1 with the user's own key. Snippets only, as for Brave.
public struct KagiProvider: WebSearchProvider {
    public let keys: any ProviderKeyStore
    public init(keys: any ProviderKeyStore) { self.keys = keys }

    public var id: String { "kagi" }
    public var displayName: String { "Kagi" }
    public var domains: [String] { ["kagi.com"] }
    public var hasCredentials: Bool { !(keys.key(for: id) ?? "").isEmpty }
    public static let endpoint = URL(string: "https://kagi.com/api/v1/search")!

    struct Answer: Decodable {
        struct Data: Decodable { var search: [Item]? }
        struct Item: Decodable { var title: String; var url: String; var snippet: String? }
        var data: Data?
    }

    public func body(_ query: String, limit: Int) -> Data {
        (try? JSONSerialization.data(withJSONObject: ["query": query, "limit": limit], options: [.sortedKeys])) ?? Data()
    }

    public var requestHost: String { "kagi.com" }

    public func search(_ query: String, limit: Int, gate: NetworkGate, initiator: Initiator, disclosureId: String?) async throws -> [WebResult] {
        guard let key = keys.key(for: id), !key.isEmpty else { throw WebLookupError.missingKey(id) }
        let request = searchRequest(Self.endpoint, method: .post, initiator: initiator, purpose: "Search the web (Kagi)",
                                    headers: ["Authorization": "Bearer \(key)", "Content-Type": "application/json",
                                              "Accept": "application/json"],
                                    body: body(query, limit: limit), query: query, disclosureId: disclosureId)
        let response = try await gate.send(request)
        try WebText.check(response)
        guard let answer = try? JSONDecoder().decode(Answer.self, from: response.body) else { throw WebLookupError.unreadableResponse }
        return (answer.data?.search ?? []).prefix(limit).compactMap { WebText.result(title: $0.title, url: $0.url, snippet: $0.snippet) }
    }

    public func canRead(_ url: URL) -> Bool { false }
    public func read(_ url: URL, gate: NetworkGate, initiator: Initiator) async throws -> WebPage {
        throw WebLookupError.urlNotFromResults(url.absoluteString)
    }
}
