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
                clock: @escaping @Sendable () -> Date = { Date() },
                hostResolver: (@Sendable (_ host: String) async -> [String])? = nil) {
        self.policy = policy; self.transport = transport; self.log = log; self.clock = clock
        self.hostResolver = hostResolver
    }

    /// Checks that a request's `disclosureId` is an approved disclosure for its host (the safety
    /// engine's confirmation manager). Without one, requests carrying user content are refused.
    private var disclosureVerifier: (@Sendable (_ id: String, _ host: String) async -> Bool)?
    public func setDisclosureVerifier(_ verifier: (@Sendable (_ id: String, _ host: String) async -> Bool)?) {
        disclosureVerifier = verifier
    }

    /// Resolves a host name to its IP addresses, for the model-endpoint address check. Without
    /// one, a model endpoint must be given as an IP address.
    private var hostResolver: (@Sendable (_ host: String) async -> [String])?
    public func setHostResolver(_ resolver: (@Sendable (_ host: String) async -> [String])?) {
        hostResolver = resolver
    }

    public var isOffline: Bool { policy.offline }
    public func setOffline(_ offline: Bool) { policy.offline = offline }
    public func update(_ change: @Sendable (inout NetworkPolicy) -> Void) { change(&policy) }

    /// A request whose response body is returned in memory.
    public func send(_ request: NetworkRequest) async throws -> NetworkResponse {
        let transport = self.transport
        return try await perform(request) { r in
            let response = try await transport.send(r)
            return (response, response.body.count)
        }
    }

    /// A request whose body streams into `file` (see `NetworkTransport.download`).
    public func download(_ request: NetworkRequest, to file: URL,
                         progress: @escaping @Sendable (Int64) -> Void = { _ in }) async throws -> NetworkResponse {
        let transport = self.transport
        return try await perform(request) { r in
            let counter = Counter()
            let response = try await transport.download(r, to: file) { n in counter.set(n); progress(n) }
            return (response, Int(counter.value))
        }
    }

    private func perform(_ request: NetworkRequest,
                         _ operation: @Sendable (NetworkRequest) async throws -> (NetworkResponse, Int)) async throws -> NetworkResponse {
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
            if case .modelEndpoint(let endpoint) = current.initiator {
                // A name must resolve only to private addresses, checked before each request.
                let bare = PrivateAddress.bare(host)
                if !PrivateAddress.isLiteral(bare) {
                    let tailscale = policy.modelEndpoints[endpoint]?.allowTailscale ?? false
                    let addresses = await hostResolver?(bare) ?? []
                    if addresses.isEmpty || !addresses.allSatisfy({ PrivateAddress.isPrivate($0, allowTailscale: tailscale) }) {
                        let detail = addresses.isEmpty ? "\(BlockReason.notPrivateAddress.rawValue): name did not resolve"
                                                       : BlockReason.notPrivateAddress.rawValue
                        await log.record(entry(.blocked, detail: detail))
                        throw NetworkBlocked(reason: .notPrivateAddress, host: host)
                    }
                }
            }
            if current.carriesUserContent, case .modelEndpoint = current.initiator {
                // Covered by the consent given when the endpoint was added (checked by the policy).
            } else if current.carriesUserContent {
                let approved: Bool
                if let verify = disclosureVerifier, let id = current.disclosureId { approved = await verify(id, host) } else { approved = false }
                if !approved {
                    await log.record(entry(.blocked, detail: BlockReason.disclosureNotApproved.rawValue))
                    throw NetworkBlocked(reason: .disclosureNotApproved, host: host)
                }
            }
            let response: NetworkResponse
            let received: Int
            do {
                (response, received) = try await operation(current)
            } catch {
                await log.record(entry(.failed, detail: String(describing: error)))
                throw error
            }
            await log.record(entry(.completed, status: response.status, received: received))
            guard [301, 302, 303, 307, 308].contains(response.status),
                  let location = response.header("Location"),
                  let next = URL(string: location, relativeTo: current.url)?.absoluteURL else {
                return response
            }
            if case .modelEndpoint = current.initiator {
                await log.record(NetworkLogEntry(
                    initiator: current.initiator.description, purpose: current.purpose, method: current.method.rawValue,
                    host: next.host ?? "?", path: NetworkLogEntry.redactedPath(next), bytesSent: 0, bytesReceived: 0,
                    payloadSummary: "", outcome: .blocked, detail: BlockReason.redirectRefused.rawValue, redirectedFrom: id))
                throw NetworkBlocked(reason: .redirectRefused, host: next.host ?? "?")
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

/// Latest progress value, written from the transport's callback thread.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Int64 = 0
    var value: Int64 { lock.lock(); defer { lock.unlock() }; return _value }
    func set(_ v: Int64) { lock.lock(); _value = v; lock.unlock() }
}
