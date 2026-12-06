import Foundation
import OpCore

public struct NetworkBlocked: Error, Sendable, Hashable, CustomStringConvertible {
    public var reason: BlockReason
    public var host: String
    public var description: String { "network request to \(host) blocked: \(reason.rawValue)" }
}

/// The only way the app reaches the network (PRD: "All app networking goes through OpNetwork").
/// Every request is checked against the policy, sent through the transport, and logged, whether it
/// was allowed, blocked or failed. Redirects are followed here, re-checking the policy at each hop.
public actor NetworkGate {
    public private(set) var policy: NetworkPolicy
    let transport: any NetworkTransport
    let log: any NetworkLogSink
    let clock: @Sendable () -> Date
    public static let maxRedirects = 5

    public init(policy: NetworkPolicy, transport: any NetworkTransport, log: any NetworkLogSink,
                clock: @escaping @Sendable () -> Date = { Date() }) {
        self.policy = policy; self.transport = transport; self.log = log; self.clock = clock
    }

    public var isOffline: Bool { policy.offline }
    public func setOffline(_ offline: Bool) { policy.offline = offline }
    public func update(_ change: @Sendable (inout NetworkPolicy) -> Void) { change(&policy) }

    public func send(_ request: NetworkRequest) async throws -> NetworkResponse {
        var current = request
        var previousId: String?
        for hop in 0...Self.maxRedirects {
            let id = UUID().uuidString
            let started = clock()
            let host = current.url.host ?? "?"
            func entry(_ outcome: NetworkLogEntry.Outcome, status: Int? = nil, detail: String? = nil, received: Int = 0) -> NetworkLogEntry {
                NetworkLogEntry(
                    id: id, timestamp: started, initiator: current.initiator.description, purpose: current.purpose,
                    method: current.method.rawValue, host: host, path: NetworkLogEntry.redactedPath(current.url),
                    bytesSent: current.body?.count ?? 0, bytesReceived: received, payloadSummary: current.payloadSummary,
                    outcome: outcome, status: status, detail: detail,
                    durationMs: max(0, clock().timeIntervalSince(started) * 1000), redirectedFrom: previousId)
            }
            if case .block(let reason) = policy.evaluate(current) {
                await log.record(entry(.blocked, detail: reason.rawValue))
                throw NetworkBlocked(reason: reason, host: host)
            }
            let response: NetworkResponse
            do {
                response = try await transport.send(current)
            } catch {
                await log.record(entry(.failed, detail: String(describing: error)))
                throw error
            }
            await log.record(entry(.completed, status: response.status, received: response.body.count))
            guard [301, 302, 303, 307, 308].contains(response.status),
                  let location = response.header("Location"),
                  let next = URL(string: location, relativeTo: current.url)?.absoluteURL else {
                return response
            }
            if hop == Self.maxRedirects { break }
            // 303 (and 301/302 for POST, as browsers do) continue as GET without a body.
            if response.status == 303 || (current.method == .post && [301, 302].contains(response.status)) {
                current.method = .get
                current.body = nil
            }
            current.url = next
            previousId = id
        }
        let host = current.url.host ?? "?"
        await log.record(NetworkLogEntry(
            initiator: current.initiator.description, purpose: current.purpose, method: current.method.rawValue,
            host: host, path: NetworkLogEntry.redactedPath(current.url), bytesSent: 0, bytesReceived: 0,
            payloadSummary: current.payloadSummary, outcome: .blocked, detail: BlockReason.tooManyRedirects.rawValue,
            redirectedFrom: previousId))
        throw NetworkBlocked(reason: .tooManyRedirects, host: host)
    }
}
