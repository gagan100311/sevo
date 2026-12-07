import Foundation
import OpCore
import OpNetwork

/// Wikipedia through the MediaWiki Action API (stable, unlike the RESTBase `rest_v1` routes that
/// Wikimedia is retiring). One request per search returns titles, links and intro extracts.
/// Free, no account; Wikimedia asks for a descriptive User-Agent and modest request rates.
public struct WikipediaProvider: WebSearchProvider {
    public static let userAgent = "Sevo/0.1 (https://github.com/gagan100311/sevo; local-first assistant)"
    public static let snippetLimit = 600
    public static let pageLimit = 6000

    public let language: String
    public var id: String { "wikipedia" }
    public var displayName: String { "Wikipedia" }
    public var domains: [String] { ["wikipedia.org"] }
    var host: String { "\(language).wikipedia.org" }

    /// `language` is a Wikipedia language code ("en", "de", "pt-br"); anything else falls back to "en".
    public init(language: String = "en") {
        let l = language.lowercased()
        let ok = (2...12).contains(l.count) && l.allSatisfy { ($0 >= "a" && $0 <= "z") || $0 == "-" }
        self.language = ok ? l : "en"
    }

    func apiURL(_ items: [URLQueryItem]) -> URL {
        var c = URLComponents()
        c.scheme = "https"; c.host = host; c.path = "/w/api.php"
        c.queryItems = [URLQueryItem(name: "action", value: "query"), URLQueryItem(name: "format", value: "json"),
                        URLQueryItem(name: "formatversion", value: "2")] + items
        // URLComponents leaves "+" alone, which servers read as a space.
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return c.url!
    }

    func request(_ url: URL, initiator: Initiator, purpose: String, payload: String) -> NetworkRequest {
        NetworkRequest(url, initiator: initiator, purpose: purpose,
                       headers: ["User-Agent": Self.userAgent, "Accept": "application/json"], payloadSummary: payload)
    }

    public func searchURL(_ query: String, limit: Int) -> URL {
        apiURL([URLQueryItem(name: "generator", value: "search"), URLQueryItem(name: "gsrsearch", value: query),
                URLQueryItem(name: "gsrlimit", value: String(limit)), URLQueryItem(name: "prop", value: "extracts|info"),
                URLQueryItem(name: "exintro", value: "1"), URLQueryItem(name: "explaintext", value: "1"),
                URLQueryItem(name: "exlimit", value: String(limit)), URLQueryItem(name: "inprop", value: "url"),
                URLQueryItem(name: "redirects", value: "1")])
    }

    public func pageURL(title: String) -> URL {
        apiURL([URLQueryItem(name: "titles", value: title), URLQueryItem(name: "prop", value: "extracts|info"),
                URLQueryItem(name: "explaintext", value: "1"), URLQueryItem(name: "inprop", value: "url"),
                URLQueryItem(name: "redirects", value: "1")])
    }

    public var requestHost: String { host }

    /// Wikipedia search matches article text, so a leading "what is the" pulls in articles about
    /// questions. The topic goes to the search; the log still shows the query as asked.
    public static func topic(_ query: String) -> String {
        let lower = query.lowercased()
        let openers = ["what is the ", "what are the ", "what was the ", "what is a ", "what is an ", "what is ", "what are ", "what was ",
                       "who is the ", "who was the ", "who is ", "who was ", "who were ", "where is the ", "where is ", "where are ",
                       "when was the ", "when was ", "when is ", "which is the ", "tell me about ", "define "]
        for opener in openers where lower.hasPrefix(opener) && query.count > opener.count + 2 {
            return String(query.dropFirst(opener.count))
        }
        return query
    }

    public func search(_ query: String, limit: Int, gate: NetworkGate, initiator: Initiator, disclosureId: String?) async throws -> [WebResult] {
        let response = try await gate.send(searchRequest(searchURL(Self.topic(query), limit: limit), initiator: initiator, purpose: "Search Wikipedia",
                                                         headers: ["User-Agent": Self.userAgent, "Accept": "application/json"],
                                                         query: query, disclosureId: disclosureId))
        let pages = try Self.pages(response)
        return pages.compactMap { page in
            guard let url = page.fullurl, let parsed = URL(string: url), canRead(parsed) else { return nil }
            return WebResult(title: page.title, url: url, source: parsed.host ?? host,
                             snippet: Self.cut(page.extract ?? "", to: Self.snippetLimit).text)
        }
    }

    public func canRead(_ url: URL) -> Bool {
        guard url.scheme == "https", url.user == nil, url.password == nil, let h = url.host?.lowercased(),
              NetworkPolicy.hostMatches(h, "wikipedia.org"), url.path.hasPrefix("/wiki/") else { return false }
        return !url.path.dropFirst("/wiki/".count).isEmpty
    }

    public func read(_ url: URL, gate: NetworkGate, initiator: Initiator) async throws -> WebPage {
        let raw = String(url.path.dropFirst("/wiki/".count))
        let title = raw.replacingOccurrences(of: "_", with: " ")
        let response = try await gate.send(request(pageURL(title: title), initiator: initiator,
                                                   purpose: "Read Wikipedia page \"\(title)\"", payload: ""))
        guard let page = try Self.pages(response).first, page.missing != true else { throw WebLookupError.unreadableResponse }
        let cut = Self.cut(page.extract ?? "", to: Self.pageLimit)
        return WebPage(title: page.title, url: page.fullurl ?? url.absoluteString, source: url.host ?? host,
                       text: cut.text, truncated: cut.truncated)
    }

    struct Page: Decodable {
        var title: String
        var index: Int?
        var extract: String?
        var fullurl: String?
        var missing: Bool?
    }

    struct Envelope: Decodable {
        struct Query: Decodable { var pages: [Page]? }
        var query: Query?
    }

    /// Decodes an Action API answer; pages come back in search-rank order (`index`).
    static func pages(_ response: NetworkResponse) throws -> [Page] {
        if response.status == 429 { throw WebLookupError.rateLimited }
        guard response.status == 200 else { throw WebLookupError.badStatus(response.status) }
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: response.body) else {
            throw WebLookupError.unreadableResponse
        }
        return (envelope.query?.pages ?? []).sorted { ($0.index ?? .max) < ($1.index ?? .max) }
    }

    /// Cuts at the last sentence or word end before `limit` characters.
    static func cut(_ text: String, to limit: Int) -> (text: String, truncated: Bool) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count > limit else { return (t, false) }
        let head = String(t.prefix(limit))
        if let r = head.range(of: ". ", options: .backwards), head.distance(from: head.startIndex, to: r.lowerBound) > limit / 2 {
            return (String(head[..<r.lowerBound]) + ".", true)
        }
        if let r = head.range(of: " ", options: .backwards) { return (String(head[..<r.lowerBound]) + "…", true) }
        return (head + "…", true)
    }
}
