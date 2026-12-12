import Foundation
import OpCore

/// Who is asking for network access. Every request names one; the policy decides per initiator.
public enum Initiator: Sendable, Hashable, Codable, CustomStringConvertible {
    /// A built-in app feature with a fixed domain list in code (for example "modelCatalogue").
    case app(feature: String)
    /// A Skill; it may reach only the domains in its manifest's `networkDomains`.
    case skill(id: String)
    /// The model and asset downloader.
    case modelDownload
    /// Update checks (Sparkle, from M6).
    case updater
    /// A model server the user added on their own network (docs/design/network-model-provider.md).
    /// It may reach only that endpoint, and only at a private address.
    case modelEndpoint(id: String)

    public var description: String {
        switch self {
        case .app(let feature): "app:\(feature)"
        case .skill(let id): "skill:\(id)"
        case .modelDownload: "modelDownload"
        case .updater: "updater"
        case .modelEndpoint(let id): "modelEndpoint:\(id)"
        }
    }
}

public enum HTTPMethod: String, Sendable, Codable { case get = "GET", head = "HEAD", post = "POST", put = "PUT", delete = "DELETE" }

/// One request through the gate. `purpose` and `payloadSummary` are user-facing: they appear in the
/// network activity log as written, so they describe the request without containing personal content.
public struct NetworkRequest: Sendable, Hashable {
    public var method: HTTPMethod
    public var url: URL
    public var headers: [String: String]
    public var body: Data?
    public var initiator: Initiator
    /// Why, in one short sentence: "Download Qwen3.5-4B (file 2 of 4)".
    public var purpose: String
    /// What is sent, without the content itself: "search query, 14 characters". Empty for plain GETs.
    public var payloadSummary: String
    /// True when the request carries the user's content (file text, clipboard, selected text,
    /// contacts, a message). Such requests need `disclosureId`.
    public var carriesUserContent: Bool
    /// The confirmation the user approved for this action (PRD: per-action disclosure). From M5 the
    /// safety engine issues and checks these; in M4 the gate requires one to be present.
    public var disclosureId: String?
    /// Byte range for resumable downloads ("bytes=1000-").
    public var range: String?
    /// How long to wait for the response, in seconds. Nil keeps the transport's default (60 s).
    /// A network model on a CPU-only server can take minutes for one generation.
    public var timeout: Double?

    public init(_ url: URL, method: HTTPMethod = .get, initiator: Initiator, purpose: String,
                headers: [String: String] = [:], body: Data? = nil, payloadSummary: String = "",
                carriesUserContent: Bool = false, disclosureId: String? = nil, range: String? = nil,
                timeout: Double? = nil) {
        self.method = method; self.url = url; self.initiator = initiator; self.purpose = purpose
        self.headers = headers; self.body = body; self.payloadSummary = payloadSummary
        self.carriesUserContent = carriesUserContent; self.disclosureId = disclosureId; self.range = range
        self.timeout = timeout
    }
}

public struct NetworkResponse: Sendable, Hashable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status; self.headers = headers; self.body = body
    }

    /// Header lookup, case-insensitive.
    public func header(_ name: String) -> String? {
        let lower = name.lowercased()
        return headers.first { $0.key.lowercased() == lower }?.value
    }
}

/// Moves bytes. Implementations must not follow redirects themselves (the gate does, re-checking
/// policy at each hop), must not store cookies or credentials, and must not cache.
public protocol NetworkTransport: Sendable {
    func send(_ request: NetworkRequest) async throws -> NetworkResponse

    /// Streams the body of a 200 or 206 response into `file` (206 appends; 200 replaces whatever the
    /// file held, so a server that ignores a Range header cannot corrupt a resumed download). Other
    /// statuses write nothing. The returned response has an empty body. `progress` gets the bytes
    /// written so far by this call.
    func download(_ request: NetworkRequest, to file: URL,
                  progress: @escaping @Sendable (Int64) -> Void) async throws -> NetworkResponse
}
