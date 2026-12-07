import Foundation
import OpCore
import OpNetwork
import OpSafety

/// One search hit. Everything in it came from the web: the safety engine treats it as untrusted.
public struct WebResult: Sendable, Hashable, Codable {
    public var title: String
    public var url: String
    /// The host, shown to the user as the source ("en.wikipedia.org").
    public var source: String
    public var snippet: String

    public init(title: String, url: String, source: String, snippet: String) {
        self.title = title; self.url = url; self.source = source; self.snippet = snippet
    }
}

/// The plain text of one page, cut to a size the local model can read.
public struct WebPage: Sendable, Hashable, Codable {
    public var title: String
    public var url: String
    public var source: String
    public var text: String
    public var truncated: Bool

    public init(title: String, url: String, source: String, text: String, truncated: Bool) {
        self.title = title; self.url = url; self.source = source; self.text = text; self.truncated = truncated
    }
}

public enum WebLookupError: Error, Sendable, Hashable, CustomStringConvertible {
    case disabled
    case providerNotEnabled(String)
    case unknownProvider(String)
    case emptyQuery
    case queryTooLong(Int)
    case urlNotFromResults(String)
    case badStatus(Int)
    case unreadableResponse
    case rateLimited
    case missingKey(String)
    case keyRejected

    public var description: String {
        switch self {
        case .disabled: "Web lookup is off. Turn it on in Settings to search the web."
        case .providerNotEnabled(let p): "The search provider \(p) is not turned on."
        case .unknownProvider(let p): "No search provider called \(p)."
        case .emptyQuery: "The search query is empty."
        case .queryTooLong(let n): "The search query is too long (\(n) characters, at most \(WebLookupService.maxQueryLength))."
        case .urlNotFromResults(let u): "Only pages from this task's search results can be read (\(u))."
        case .badStatus(let s): "The search provider answered with HTTP \(s)."
        case .unreadableResponse: "The search provider's answer could not be read."
        case .rateLimited: "Too many web requests in a short time. Try again in a minute."
        case .missingKey(let p): "Add your \(p) API key in Settings to use it."
        case .keyRejected: "The search provider did not accept the API key."
        }
    }
}

/// A search backend. Providers build requests and parse answers; the network itself is only
/// reached through the gate the service passes in, with the provider's initiator.
public protocol WebSearchProvider: Sendable {
    /// Stable id: "wikipedia", "brave", "kagi".
    var id: String { get }
    var displayName: String { get }
    /// The hosts this provider may reach. NetworkGate enforces them.
    var domains: [String] { get }
    /// The host a search request goes to, named in disclosures.
    var requestHost: String { get }
    /// `disclosureId` is set when the query carries personal content and the user approved
    /// sending it; the request is then marked as carrying user content.
    func search(_ query: String, limit: Int, gate: NetworkGate, initiator: Initiator, disclosureId: String?) async throws -> [WebResult]
    func read(_ url: URL, gate: NetworkGate, initiator: Initiator) async throws -> WebPage
    /// True when `url` is a page this provider can read (right host, right shape).
    func canRead(_ url: URL) -> Bool
    /// False while a provider that needs the user's own key has none.
    var hasCredentials: Bool { get }
}

extension WebSearchProvider {
    public var hasCredentials: Bool { true }

    func searchRequest(_ url: URL, method: HTTPMethod = .get, initiator: Initiator, purpose: String, headers: [String: String],
                       body: Data? = nil, query: String, disclosureId: String?) -> NetworkRequest {
        NetworkRequest(url, method: method, initiator: initiator, purpose: purpose, headers: headers, body: body,
                       payloadSummary: WebLookupService.payloadSummary(query),
                       carriesUserContent: disclosureId != nil, disclosureId: disclosureId)
    }
    public var initiator: Initiator { .app(feature: WebLookupService.feature(for: id)) }
}

/// URLs returned by searches in one task. `web.read` accepts only these, so a page cannot point
/// Sevo at an address of its choosing outside the results the user's query produced.
public final class WebResultLedger: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [String: String] = [:] // url -> provider id

    public init() {}

    func record(_ results: [WebResult], provider: String) {
        lock.lock(); defer { lock.unlock() }
        for r in results { urls[r.url] = provider }
    }

    public func provider(for url: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return urls[url]
    }

    public var all: [String] { lock.lock(); defer { lock.unlock() }; return urls.keys.sorted() }
}

/// Web lookup for one task: which providers exist, which the user turned on, and the shared
/// result ledger. Off until enabled (owner decision 2026-12-07).
public actor WebLookupService {
    public static let maxQueryLength = 300
    public static let maxResults = 5
    /// Requests allowed per rolling minute, across providers: a guard against runaway loops and a
    /// courtesy to free APIs such as Wikimedia's.
    public static let requestsPerMinute = 20

    public nonisolated let ledger: WebResultLedger
    private let gate: NetworkGate
    private var providers: [String: any WebSearchProvider]
    private var order: [String]
    public private(set) var enabled: Set<String>
    private var recent: [Date] = []
    private let now: @Sendable () -> Date

    public init(gate: NetworkGate, providers: [any WebSearchProvider], enabled: Set<String> = [],
                ledger: WebResultLedger = WebResultLedger(), now: @escaping @Sendable () -> Date = { Date() }) {
        self.gate = gate
        self.providers = Dictionary(providers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        self.order = providers.map(\.id)
        self.enabled = enabled.intersection(providers.map(\.id))
        self.ledger = ledger
        self.now = now
    }

    public static func feature(for providerId: String) -> String { "webLookup.\(providerId)" }

    /// Lets the gate accept requests carrying personal content only with a disclosure the user
    /// approved in `confirmations`.
    public static func connect(_ gate: NetworkGate, to confirmations: ConfirmationManager) async {
        await gate.setDisclosureVerifier { id, host in await confirmations.isApprovedDisclosure(id, host: host) }
    }

    public var isEnabled: Bool { !enabled.isEmpty }

    /// The first enabled provider in registration order: the default for `web.search`.
    public var defaultProvider: String? { order.first { enabled.contains($0) } }

    /// Turns a provider on or off and updates the gate's allowlist to match, so a disabled
    /// provider cannot be reached even by mistake.
    public func setEnabled(_ providerId: String, _ on: Bool) async throws {
        guard let p = providers[providerId] else { throw WebLookupError.unknownProvider(providerId) }
        if on && !p.hasCredentials { throw WebLookupError.missingKey(providerId) }
        if on { enabled.insert(providerId) } else { enabled.remove(providerId) }
        await syncPolicy()
    }

    /// Writes the enabled providers' domains into the gate policy and removes the others.
    public func syncPolicy() async {
        let entries = Dictionary(uniqueKeysWithValues: providers.values.map {
            (Self.feature(for: $0.id), enabled.contains($0.id) ? $0.domains : [])
        })
        await gate.update { policy in
            for (feature, domains) in entries {
                if domains.isEmpty { policy.appDomains.removeValue(forKey: feature) } else { policy.appDomains[feature] = domains }
            }
        }
    }

    func provider(_ id: String?) throws -> any WebSearchProvider {
        guard isEnabled else { throw WebLookupError.disabled }
        guard let id = id ?? defaultProvider else { throw WebLookupError.disabled }
        guard let p = providers[id] else { throw WebLookupError.unknownProvider(id) }
        guard enabled.contains(id) else { throw WebLookupError.providerNotEnabled(id) }
        return p
    }

    private func spend() throws {
        let t = now()
        recent.removeAll { t.timeIntervalSince($0) >= 60 }
        guard recent.count < Self.requestsPerMinute else { throw WebLookupError.rateLimited }
        recent.append(t)
    }

    public static func normalizedQuery(_ raw: String) throws -> String {
        let q = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !q.isEmpty else { throw WebLookupError.emptyQuery }
        guard q.count <= maxQueryLength else { throw WebLookupError.queryTooLong(q.count) }
        return q
    }

    public func search(_ rawQuery: String, provider providerId: String? = nil, limit: Int = 3,
                       disclosureId: String? = nil) async throws -> (provider: String, results: [WebResult]) {
        let p = try provider(providerId)
        let query = try Self.normalizedQuery(rawQuery)
        try spend()
        let results = try await p.search(query, limit: min(max(1, limit), Self.maxResults), gate: gate, initiator: p.initiator,
                                         disclosureId: disclosureId)
        ledger.record(results, provider: p.id)
        return (p.id, results)
    }

    /// What a search would send and where, for the disclosure confirmation.
    public func disclosure(query rawQuery: String, provider providerId: String? = nil) throws -> (host: String, payloadSummary: String) {
        let p = try provider(providerId)
        return (p.requestHost, Self.payloadSummary(try Self.normalizedQuery(rawQuery)))
    }

    public static func payloadSummary(_ query: String) -> String { "search query: \"\(query)\"" }

    public func read(_ rawURL: String) async throws -> WebPage {
        guard let providerId = ledger.provider(for: rawURL), let url = URL(string: rawURL) else {
            throw WebLookupError.urlNotFromResults(rawURL)
        }
        let p = try provider(providerId)
        guard p.canRead(url) else { throw WebLookupError.urlNotFromResults(rawURL) }
        try spend()
        return try await p.read(url, gate: gate, initiator: p.initiator)
    }
}
