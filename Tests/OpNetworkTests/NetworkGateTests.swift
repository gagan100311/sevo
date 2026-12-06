import Foundation
import XCTest
import OpCore
@testable import OpNetwork

/// Records requests and answers from a script: URL string -> response.
final class FakeTransport: NetworkTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _sent: [NetworkRequest] = []
    let responses: [String: NetworkResponse]
    let failing: Set<String>

    init(_ responses: [String: NetworkResponse] = [:], failing: Set<String> = []) {
        self.responses = responses; self.failing = failing
    }

    var sent: [NetworkRequest] { locked { _sent } }
    func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    struct Failure: Error {}

    func send(_ request: NetworkRequest) async throws -> NetworkResponse {
        locked { _sent.append(request) }
        if failing.contains(request.url.absoluteString) { throw Failure() }
        return responses[request.url.absoluteString] ?? NetworkResponse(status: 200, body: Data("ok".utf8))
    }

    func download(_ request: NetworkRequest, to file: URL, progress: @escaping @Sendable (Int64) -> Void) async throws -> NetworkResponse {
        var r = try await send(request)
        if r.status == 200 { try r.body.write(to: file); progress(Int64(r.body.count)) }
        r.body = Data()
        return r
    }
}

final class NetworkGateTests: XCTestCase {
    let policy = NetworkPolicy(
        appDomains: ["modelCatalogue": ["huggingface.co"]],
        skillDomains: ["com.example.weather": ["api.weather.example"]],
        modelDownloadDomains: ["huggingface.co", "*.hf.co"])

    func url(_ s: String) -> URL { URL(string: s)! }

    // MARK: Policy

    func testPolicyRules() {
        func decide(_ r: NetworkRequest, _ p: NetworkPolicy? = nil) -> PolicyDecision { (p ?? policy).evaluate(r) }
        let ok = NetworkRequest(url("https://huggingface.co/api/models"), initiator: .app(feature: "modelCatalogue"), purpose: "List models")
        XCTAssertEqual(decide(ok), .allow)

        var offline = policy; offline.offline = true
        XCTAssertEqual(decide(ok, offline), .block(.offline))

        XCTAssertEqual(decide(NetworkRequest(url("http://huggingface.co/x"), initiator: .app(feature: "modelCatalogue"), purpose: "p")), .block(.notHTTPS))
        XCTAssertEqual(decide(NetworkRequest(url("https://user:pw@huggingface.co/x"), initiator: .app(feature: "modelCatalogue"), purpose: "p")), .block(.credentialsInURL))
        XCTAssertEqual(decide(NetworkRequest(url("https://evil.example/x"), initiator: .app(feature: "modelCatalogue"), purpose: "p")), .block(.domainNotAllowed))
        XCTAssertEqual(decide(NetworkRequest(url("https://huggingface.co.evil.example/x"), initiator: .app(feature: "modelCatalogue"), purpose: "p")), .block(.domainNotAllowed))
        XCTAssertEqual(decide(NetworkRequest(url("https://cdn-lfs.huggingface.co/x"), initiator: .modelDownload, purpose: "p")), .allow)
        XCTAssertEqual(decide(NetworkRequest(url("https://cas-bridge.xethub.hf.co/x"), initiator: .modelDownload, purpose: "p")), .allow)
        XCTAssertEqual(decide(NetworkRequest(url("https://hf.co/x"), initiator: .modelDownload, purpose: "p")), .block(.domainNotAllowed))  // "*." is subdomains only
        XCTAssertEqual(decide(NetworkRequest(url("https://huggingface.co/x"), initiator: .skill(id: "com.example.weather"), purpose: "p")), .block(.domainNotAllowed))
        XCTAssertEqual(decide(NetworkRequest(url("https://api.weather.example/x"), initiator: .skill(id: "unknown.skill"), purpose: "p")), .block(.initiatorHasNoNetwork))
        XCTAssertEqual(decide(NetworkRequest(url("https://huggingface.co/x"), initiator: .updater, purpose: "p")), .block(.initiatorHasNoNetwork))

        let content = NetworkRequest(url("https://api.weather.example/x"), method: .post, initiator: .skill(id: "com.example.weather"),
                                     purpose: "p", body: Data("my notes".utf8), carriesUserContent: true)
        XCTAssertEqual(decide(content), .block(.userContentWithoutDisclosure))
        var disclosed = content; disclosed.disclosureId = "confirmation-123"
        XCTAssertEqual(decide(disclosed), .allow)
    }

    func testHostMatching() {
        XCTAssertTrue(NetworkPolicy.hostMatches("HuggingFace.co", "huggingface.co"))
        XCTAssertTrue(NetworkPolicy.hostMatches("a.b.huggingface.co", "huggingface.co"))
        XCTAssertFalse(NetworkPolicy.hostMatches("nothuggingface.co", "huggingface.co"))
        XCTAssertFalse(NetworkPolicy.hostMatches("huggingface.co", "*.huggingface.co"))
        XCTAssertFalse(NetworkPolicy.hostMatches("", "huggingface.co"))
    }

    // MARK: Gate

    func testAllowedRequestIsSentAndLogged() async throws {
        let transport = FakeTransport()
        let log = MemoryNetworkLog()
        let gate = NetworkGate(policy: policy, transport: transport, log: log)
        let r = try await gate.send(NetworkRequest(url("https://huggingface.co/api/models?search=qwen&token=secret#frag"),
                                                   initiator: .app(feature: "modelCatalogue"), purpose: "Search the model catalogue",
                                                   payloadSummary: "search term, 4 characters"))
        XCTAssertEqual(r.status, 200)
        XCTAssertEqual(transport.sent.count, 1)
        let entries = await log.entries
        XCTAssertEqual(entries.count, 1)
        let e = entries[0]
        XCTAssertEqual(e.outcome, .completed)
        XCTAssertEqual(e.status, 200)
        XCTAssertEqual(e.host, "huggingface.co")
        XCTAssertEqual(e.path, "/api/models?search=…&token=…")
        XCTAssertFalse(e.path.contains("secret"))
        XCTAssertEqual(e.initiator, "app:modelCatalogue")
        XCTAssertEqual(e.purpose, "Search the model catalogue")
        XCTAssertEqual(e.payloadSummary, "search term, 4 characters")
        XCTAssertEqual(e.bytesReceived, 2)
    }

    func testBlockedRequestNeverReachesTransportButIsLogged() async {
        let transport = FakeTransport()
        let log = MemoryNetworkLog()
        let gate = NetworkGate(policy: policy, transport: transport, log: log)
        await gate.setOffline(true)
        do {
            _ = try await gate.send(NetworkRequest(url("https://huggingface.co/x"), initiator: .modelDownload, purpose: "Download"))
            XCTFail("expected a block")
        } catch let blocked as NetworkBlocked {
            XCTAssertEqual(blocked.reason, .offline)
        } catch {
            XCTFail("unexpected \(error)")
        }
        XCTAssertTrue(transport.sent.isEmpty)
        let entries = await log.entries
        XCTAssertEqual(entries.map(\.outcome), [.blocked])
        XCTAssertEqual(entries.first?.detail, "offline")
    }

    func testTransportFailureIsLogged() async {
        let transport = FakeTransport(failing: ["https://huggingface.co/down"])
        let log = MemoryNetworkLog()
        let gate = NetworkGate(policy: policy, transport: transport, log: log)
        do {
            _ = try await gate.send(NetworkRequest(url("https://huggingface.co/down"), initiator: .modelDownload, purpose: "Download"))
            XCTFail("expected a failure")
        } catch {}
        let entries = await log.entries
        XCTAssertEqual(entries.map(\.outcome), [.failed])
    }

    func testRedirectToAllowedHostIsFollowedAndEachHopLogged() async throws {
        let transport = FakeTransport([
            "https://huggingface.co/q/model.gguf": NetworkResponse(status: 302, headers: ["location": "https://cdn-lfs.huggingface.co/blob/1"]),
        ])
        let log = MemoryNetworkLog()
        let gate = NetworkGate(policy: policy, transport: transport, log: log)
        let r = try await gate.send(NetworkRequest(url("https://huggingface.co/q/model.gguf"), initiator: .modelDownload, purpose: "Download"))
        XCTAssertEqual(r.status, 200)
        XCTAssertEqual(transport.sent.map(\.url.absoluteString), ["https://huggingface.co/q/model.gguf", "https://cdn-lfs.huggingface.co/blob/1"])
        let entries = await log.entries
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[1].redirectedFrom, entries[0].id)
        XCTAssertEqual(entries[1].host, "cdn-lfs.huggingface.co")
    }

    func testRedirectToOtherHostIsBlocked() async {
        let transport = FakeTransport([
            "https://huggingface.co/x": NetworkResponse(status: 301, headers: ["Location": "https://tracker.example/collect"]),
        ])
        let log = MemoryNetworkLog()
        let gate = NetworkGate(policy: policy, transport: transport, log: log)
        do {
            _ = try await gate.send(NetworkRequest(url("https://huggingface.co/x"), initiator: .modelDownload, purpose: "Download"))
            XCTFail("expected a block")
        } catch let blocked as NetworkBlocked {
            XCTAssertEqual(blocked.reason, .domainNotAllowed)
            XCTAssertEqual(blocked.host, "tracker.example")
        } catch {
            XCTFail("unexpected \(error)")
        }
        XCTAssertEqual(transport.sent.count, 1)
        let outcomes = await log.entries.map(\.outcome)
        XCTAssertEqual(outcomes, [.completed, .blocked])
    }

    func testRedirectLoopStops() async {
        let transport = FakeTransport([
            "https://huggingface.co/a": NetworkResponse(status: 302, headers: ["Location": "/b"]),
            "https://huggingface.co/b": NetworkResponse(status: 302, headers: ["Location": "/a"]),
        ])
        let log = MemoryNetworkLog()
        let gate = NetworkGate(policy: policy, transport: transport, log: log)
        do {
            _ = try await gate.send(NetworkRequest(url("https://huggingface.co/a"), initiator: .modelDownload, purpose: "Download"))
            XCTFail("expected a block")
        } catch let blocked as NetworkBlocked {
            XCTAssertEqual(blocked.reason, .tooManyRedirects)
        } catch {
            XCTFail("unexpected \(error)")
        }
        XCTAssertEqual(transport.sent.count, NetworkGate.maxRedirects + 1)
    }

    func testSeeOtherSwitchesToGetWithoutBody() async throws {
        let transport = FakeTransport([
            "https://api.weather.example/submit": NetworkResponse(status: 303, headers: ["Location": "/result"]),
        ])
        let gate = NetworkGate(policy: policy, transport: transport, log: MemoryNetworkLog())
        _ = try await gate.send(NetworkRequest(url("https://api.weather.example/submit"), method: .post, initiator: .skill(id: "com.example.weather"),
                                               purpose: "Look up the forecast", body: Data("city=Pune".utf8), payloadSummary: "city name"))
        XCTAssertEqual(transport.sent.last?.method, .get)
        XCTAssertNil(transport.sent.last?.body)
    }
}

final class SHA256Tests: XCTestCase {
    func testNISTVectors() {
        XCTAssertEqual(SHA256.hex(Data()), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(SHA256.hex(Data("abc".utf8)), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(SHA256.hex(Data("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)),
                       "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
        XCTAssertEqual(SHA256.hex(Data(repeating: UInt8(ascii: "a"), count: 1_000_000)),
                       "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
    }

    func testIncrementalMatchesOneShot() {
        let data = Data((0..<1000).map { UInt8($0 % 251) })
        var s = SHA256()
        for chunk in stride(from: 0, to: data.count, by: 37) {
            s.update(data.subdata(in: chunk..<min(chunk + 37, data.count)))
        }
        XCTAssertEqual(s.finalize().map { String(format: "%02x", $0) }.joined(), SHA256.hex(data))
    }
}
