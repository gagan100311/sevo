import Foundation
import XCTest
import OpCore
@testable import OpNetwork

/// Answers every request with one canned response and records what was sent.
final class OneReplyTransport: NetworkTransport, @unchecked Sendable {
    private let lock = NSLock()
    let reply: NetworkResponse
    private var _sent: [NetworkRequest] = []
    var sent: [NetworkRequest] { lock.withLock { _sent } }
    init(_ reply: NetworkResponse = NetworkResponse(status: 200, body: Data("{}".utf8))) { self.reply = reply }
    func send(_ request: NetworkRequest) async throws -> NetworkResponse {
        lock.withLock { _sent.append(request) }
        return reply
    }
    func download(_ request: NetworkRequest, to file: URL, progress: @escaping @Sendable (Int64) -> Void) async throws -> NetworkResponse {
        NetworkResponse(status: 405)
    }
}

/// docs/design/network-model-provider.md: private addresses only, the one configured endpoint,
/// HTTP allowed there, consent instead of per-action disclosure, no redirects.
final class ModelEndpointPolicyTests: XCTestCase {
    func url(_ s: String) -> URL { URL(string: s)! }

    // MARK: PrivateAddress

    func testPrivateRanges() {
        for host in ["10.0.0.1", "10.255.255.255", "172.16.0.1", "172.31.255.254", "192.168.1.20", "127.0.0.1", "127.8.9.10",
                     "169.254.10.1", "::1", "[::1]", "fe80::1", "fe80::1%en0", "[fe80::abcd:1]", "fd12:3456:789a::1", "fc00::1",
                     "::ffff:192.168.1.2", "::ffff:c0a8:0102", "FD7A:115C:A1E0::1"] {
            XCTAssertTrue(PrivateAddress.isPrivate(host), host)
        }
    }

    func testPublicAndNonAddresses() {
        for host in ["8.8.8.8", "172.15.255.255", "172.32.0.1", "192.169.0.1", "11.0.0.1", "0.0.0.0", "255.255.255.255",
                     "100.64.0.1", "100.127.255.255", "2001:4860:4860::8888", "::", "::ffff:8.8.8.8", "ff02::1", "fec0::1",
                     "api.openai.com", "nas.local", "192.168.1", "192.168.01.1", "192.168.1.256", "1::2::3", "12345::", "", "localhost"] {
            XCTAssertFalse(PrivateAddress.isPrivate(host), host)
        }
    }

    func testTailscaleOnlyWhenAllowed() {
        XCTAssertNil(PrivateAddress.kind(of: "100.100.1.2"))
        XCTAssertEqual(PrivateAddress.kind(of: "100.100.1.2", allowTailscale: true), .tailscale)
        XCTAssertNil(PrivateAddress.kind(of: "100.128.0.1", allowTailscale: true))
        XCTAssertNil(PrivateAddress.kind(of: "100.63.255.255", allowTailscale: true))
    }

    func testLiterals() {
        XCTAssertTrue(PrivateAddress.isLiteral("8.8.8.8"))
        XCTAssertTrue(PrivateAddress.isLiteral("2001:db8::1"))
        XCTAssertTrue(PrivateAddress.isLiteral("[::1]"))
        XCTAssertFalse(PrivateAddress.isLiteral("nas.local"))
        XCTAssertFalse(PrivateAddress.isLiteral("1.2.3"))
    }

    // MARK: Policy

    var policy: NetworkPolicy {
        var p = NetworkPolicy(appDomains: ["webLookup.wikipedia": ["wikipedia.org"]])
        p.modelEndpoints = [
            "nas": ModelEndpointRule(baseURL: url("http://192.168.1.20:8080/v1"), contentConsent: true)!,
            "byname": ModelEndpointRule(baseURL: url("http://nas.local:11434/v1"), contentConsent: true)!,
            "noconsent": ModelEndpointRule(baseURL: url("http://10.0.0.5:1234/v1"))!,
            "public": ModelEndpointRule(host: "8.8.8.8", port: 80, contentConsent: true),
            "tail": ModelEndpointRule(baseURL: url("https://100.101.102.103/v1"), allowTailscale: true, contentConsent: true)!,
            "v6": ModelEndpointRule(baseURL: url("http://[fd00::20]:8080/v1"), contentConsent: true)!,
        ]
        return p
    }

    func request(_ s: String, _ id: String, content: Bool = true) -> NetworkRequest {
        NetworkRequest(url(s), method: .post, initiator: .modelEndpoint(id: id), purpose: "Plan step", body: Data("{}".utf8),
                       carriesUserContent: content)
    }

    func testOnlyTheConfiguredPrivateEndpoint() {
        let p = policy
        XCTAssertEqual(p.evaluate(request("http://192.168.1.20:8080/v1/chat/completions", "nas")), .allow)
        XCTAssertEqual(p.evaluate(request("https://192.168.1.20:8080/v1/chat/completions", "nas")), .allow)
        XCTAssertEqual(p.evaluate(request("http://[fd00::20]:8080/v1/models", "v6", content: false)), .allow)
        XCTAssertEqual(p.evaluate(request("https://100.101.102.103/v1/models", "tail")), .allow)
        // Another port, another host, another endpoint's id.
        XCTAssertEqual(p.evaluate(request("http://192.168.1.20:8081/v1/chat/completions", "nas")), .block(.domainNotAllowed))
        XCTAssertEqual(p.evaluate(request("http://192.168.1.21:8080/v1/chat/completions", "nas")), .block(.domainNotAllowed))
        XCTAssertEqual(p.evaluate(request("http://192.168.1.20:8080/v1/chat/completions", "byname")), .block(.domainNotAllowed))
        XCTAssertEqual(p.evaluate(request("http://192.168.1.20:8080/v1/chat/completions", "missing")), .block(.initiatorHasNoNetwork))
        // A public literal is refused even when someone wrote it into the policy.
        XCTAssertEqual(p.evaluate(request("http://8.8.8.8:80/v1/chat/completions", "public")), .block(.notPrivateAddress))
        // Other schemes, credentials.
        XCTAssertEqual(p.evaluate(request("ftp://192.168.1.20:8080/v1", "nas")), .block(.notHTTPS))
        XCTAssertEqual(p.evaluate(request("http://u:p@192.168.1.20:8080/v1", "nas")), .block(.credentialsInURL))
    }

    func testOfflineBlocksModelEndpoints() {
        var p = policy
        p.offline = true
        XCTAssertEqual(p.evaluate(request("http://192.168.1.20:8080/v1/chat/completions", "nas")), .block(.offline))
    }

    func testTaskTextNeedsTheSetupConsent() {
        let p = policy
        XCTAssertEqual(p.evaluate(request("http://10.0.0.5:1234/v1/chat/completions", "noconsent")), .block(.userContentWithoutDisclosure))
        XCTAssertEqual(p.evaluate(request("http://10.0.0.5:1234/v1/models", "noconsent", content: false)), .allow)
    }

    func testOtherInitiatorsKeepHTTPSOnlyAndTheirHosts() {
        var p = policy
        p.appDomains["lan"] = ["192.168.1.20"]
        XCTAssertEqual(p.evaluate(NetworkRequest(url("http://192.168.1.20:8080/x"), initiator: .app(feature: "lan"), purpose: "p")),
                       .block(.notHTTPS))
        XCTAssertEqual(p.domains(for: .modelEndpoint(id: "nas")), ["192.168.1.20"])
    }

    // MARK: Gate

    func testNameMustResolveToPrivateAddressesOnly() async throws {
        let transport = OneReplyTransport()
        let log = MemoryNetworkLog()
        let answers: [String: [String]] = ["nas.local": ["192.168.1.30", "fe80::2"]]
        let gate = NetworkGate(policy: policy, transport: transport, log: log, hostResolver: { answers[$0] ?? [] })
        _ = try await gate.send(request("http://nas.local:11434/v1/chat/completions", "byname"))
        XCTAssertEqual(transport.sent.count, 1)

        // Rebinding to a public address is refused.
        let rebound = NetworkGate(policy: policy, transport: transport, log: log,
                                  hostResolver: { _ in ["192.168.1.30", "93.184.216.34"] })
        await XCTAssertBlocked(.notPrivateAddress) { _ = try await rebound.send(self.request("http://nas.local:11434/v1/chat/completions", "byname")) }
        // No resolver, or no answer: refused.
        let none = NetworkGate(policy: policy, transport: transport, log: log)
        await XCTAssertBlocked(.notPrivateAddress) { _ = try await none.send(self.request("http://nas.local:11434/v1/chat/completions", "byname")) }
        XCTAssertEqual(transport.sent.count, 1)
        let entries = await log.entries
        XCTAssertEqual(entries.map(\.outcome), [.completed, .blocked, .blocked])
        XCTAssertEqual(entries.last?.detail, "notPrivateAddress: name did not resolve")
        XCTAssertEqual(entries.first?.initiator, "modelEndpoint:byname")
    }

    func testConsentReplacesTheDisclosureVerifier() async throws {
        let transport = OneReplyTransport()
        let gate = NetworkGate(policy: policy, transport: transport, log: MemoryNetworkLog())
        await gate.setDisclosureVerifier { _, _ in false }
        _ = try await gate.send(request("http://192.168.1.20:8080/v1/chat/completions", "nas"))
        XCTAssertEqual(transport.sent.count, 1)
    }

    func testRedirectIsRefused() async {
        let transport = OneReplyTransport(NetworkResponse(status: 302, headers: ["Location": "http://192.168.1.20:8080/elsewhere"]))
        let log = MemoryNetworkLog()
        let gate = NetworkGate(policy: policy, transport: transport, log: log)
        await XCTAssertBlocked(.redirectRefused) { _ = try await gate.send(self.request("http://192.168.1.20:8080/v1/chat/completions", "nas")) }
        XCTAssertEqual(transport.sent.count, 1)
        let entries = await log.entries
        XCTAssertEqual(entries.map(\.outcome), [.completed, .blocked])
        XCTAssertEqual(entries.last?.detail, "redirectRefused")
    }

    func testTimeoutTravelsWithTheRequest() {
        let r = NetworkRequest(url("http://192.168.1.20:8080/v1/chat/completions"), initiator: .modelEndpoint(id: "nas"),
                               purpose: "p", timeout: 300)
        XCTAssertEqual(r.timeout, 300)
        XCTAssertEqual(URLSessionTransport.urlRequest(r).timeoutInterval, 300)
    }
}

func XCTAssertBlocked(_ reason: BlockReason, file: StaticString = #filePath, line: UInt = #line,
                      _ body: () async throws -> Void) async {
    do {
        try await body()
        XCTFail("expected a block", file: file, line: line)
    } catch let blocked as NetworkBlocked {
        XCTAssertEqual(blocked.reason, reason, file: file, line: line)
    } catch {
        XCTFail("unexpected \(error)", file: file, line: line)
    }
}
