import Foundation

// The network activity log contract: OpNetwork writes entries, OpStorage keeps them, the app shows them.

/// One line of the network activity log: allowed, blocked or failed. Stored locally only.
public struct NetworkLogEntry: Sendable, Hashable, Codable {
    public enum Outcome: String, Sendable, Codable { case completed, blocked, failed }

    public var id: String
    public var timestamp: Date
    public var initiator: String
    public var purpose: String
    public var method: String
    public var host: String
    /// Path plus query with values redacted ("/search?q=…&page=…").
    public var path: String
    public var bytesSent: Int
    public var bytesReceived: Int
    public var payloadSummary: String
    public var outcome: Outcome
    /// HTTP status for completed requests.
    public var status: Int?
    /// Block reason or transport error.
    public var detail: String?
    public var durationMs: Double
    /// Set on redirect hops: the id of the entry this request followed.
    public var redirectedFrom: String?

    public init(id: String = UUID().uuidString, timestamp: Date = Date(), initiator: String, purpose: String,
                method: String, host: String, path: String, bytesSent: Int, bytesReceived: Int,
                payloadSummary: String, outcome: Outcome, status: Int? = nil, detail: String? = nil,
                durationMs: Double = 0, redirectedFrom: String? = nil) {
        self.id = id; self.timestamp = timestamp; self.initiator = initiator; self.purpose = purpose
        self.method = method; self.host = host; self.path = path; self.bytesSent = bytesSent
        self.bytesReceived = bytesReceived; self.payloadSummary = payloadSummary; self.outcome = outcome
        self.status = status; self.detail = detail; self.durationMs = durationMs; self.redirectedFrom = redirectedFrom
    }

    /// Path and query with every query value replaced by "…"; the fragment is dropped.
    public static func redactedPath(_ url: URL) -> String {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.path }
        var path = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
        if let items = components.queryItems, !items.isEmpty {
            path += "?" + items.map { $0.value == nil ? $0.name : "\($0.name)=…" }.joined(separator: "&")
        }
        return path
    }
}

/// Where log entries go: the SQLite store in the app, memory in tests.
public protocol NetworkLogSink: Sendable {
    func record(_ entry: NetworkLogEntry) async
}

