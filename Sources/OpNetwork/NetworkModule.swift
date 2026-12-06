import OpCore

/// The only module allowed to open network connections (enforced by scripts/network_lint.sh).
/// The client and activity log land in M4.
public struct NetworkActivityEntry: Sendable, Hashable, Codable {
    public var destination: String
    public var purpose: String
    public var bytesSent: Int
    public var payloadSummary: String

    public init(destination: String, purpose: String, bytesSent: Int, payloadSummary: String) {
        self.destination = destination
        self.purpose = purpose
        self.bytesSent = bytesSent
        self.payloadSummary = payloadSummary
    }
}
