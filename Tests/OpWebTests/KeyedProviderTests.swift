import Foundation
import XCTest
import OpCore
import OpNetwork
@testable import OpWeb

/// Scripted answers for Brave and Kagi, in the shapes their docs give (December 2026).
final class FakeSearchAPIs: NetworkTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _sent: [NetworkRequest] = []
    var sent: [NetworkRequest] { lock.withLock { _sent } }
    var status = 200

    static let brave = """
    {"type":"search","query":{"original":"swift 6.2 release"},"web":{"type":"search","results":[
     {"title":"Swift 6.2 Released","url":"https://www.swift.org/blog/swift-6.2-released/","description":"Swift 6.2 is now available &amp; brings <strong>approachable</strong> concurrency.","language":"en"},
     {"title":"Swift (programming language)","url":"https://en.wikipedia.org/wiki/Swift_(programming_language)","description":"Swift is a general-purpose language."},
     {"title":"Bad","url":"javascript:alert(1)","description":"x"}
    ]}}
    """
    static let kagi = """
    {"meta":{"trace":"abc","node":"us-east","ms":312},"data":{"search":[
     {"url":"https://www.swift.org/blog/swift-6.2-released/","title":"Swift 6.2 Released","snippet":"Swift 6.2 is now available.","time":"2025-09-15T00:00:00Z"},
     {"url":"https://forums.swift.org/t/6-2","title":"Swift 6.2 thread","snippet":null}
    ],"related_search":[{"title":"swift 6.3"}]}}
    """

    func send(_ request: NetworkRequest) async throws -> NetworkResponse {
        lock.withLock { _sent.append(request) }
        let host = request.url.host ?? ""
        let body = host == "api.search.brave.com" ? Self.brave : Self.kagi
        return NetworkResponse(status: status, body: Data(body.utf8))
    }

    func download(_ request: NetworkRequest, to file: URL, progress: @escaping @Sendable (Int64) -> Void) async throws -> NetworkResponse {
        NetworkResponse(status: 500)
    }
}

final class KeyedProviderTests: XCTestCase {
    func make(keys: MemoryKeyStore) -> (WebLookupService, FakeSearchAPIs, MemoryNetworkLog, NetworkGate) {
        let api = FakeSearchAPIs()
        let log = MemoryNetworkLog()
        let gate = NetworkGate(policy: NetworkPolicy(), transport: api, log: log)
        let service = WebLookupService(gate: gate, providers: [WikipediaProvider(), BraveProvider(keys: keys), KagiProvider(keys: keys)])
        return (service, api, log, gate)
    }

    func testCannotEnableWithoutKey() async throws {
        let (service, _, _, gate) = make(keys: MemoryKeyStore())
        do { try await service.setEnabled("brave", true); XCTFail() }
        catch let e as WebLookupError { XCTAssertEqual(e, .missingKey("brave")) }
        let policy = await gate.policy
        XCTAssertNil(policy.appDomains["webLookup.brave"])
    }

    func testBraveSearchUsesKeyHeaderAndPlainSnippets() async throws {
        let keys = MemoryKeyStore(["brave": "BSA-secret-123"])
        let (service, api, log, gate) = make(keys: keys)
        try await service.setEnabled("brave", true)
        let policy = await gate.policy
        XCTAssertEqual(policy.appDomains["webLookup.brave"], ["api.search.brave.com"])

        let (provider, results) = try await service.search("swift 6.2 release", provider: "brave")
        XCTAssertEqual(provider, "brave")
        XCTAssertEqual(results.count, 2, "non-web URLs are dropped")
        XCTAssertEqual(results[0].snippet, "Swift 6.2 is now available & brings approachable concurrency.")
        XCTAssertEqual(results[0].source, "www.swift.org")

        let request = try XCTUnwrap(api.sent.first)
        XCTAssertEqual(request.headers["X-Subscription-Token"], "BSA-secret-123")
        XCTAssertTrue(request.url.query!.contains("q=swift%206.2%20release"))
        XCTAssertTrue(request.url.query!.contains("text_decorations=false"))
        XCTAssertFalse(request.url.absoluteString.contains("BSA-secret"))

        let entries = await log.entries
        let logged = String(decoding: try JSONEncoder().encode(entries), as: UTF8.self)
        XCTAssertFalse(logged.contains("BSA-secret"), "the key never reaches Network Activity")
        XCTAssertTrue(logged.contains("swift 6.2 release"), "the query is shown")
    }

    func testKagiPostsJSONWithBearerKey() async throws {
        let keys = MemoryKeyStore(["kagi": "kg-secret"])
        let (service, api, _, _) = make(keys: keys)
        try await service.setEnabled("kagi", true)
        let (_, results) = try await service.search("swift 6.2 release", provider: "kagi", limit: 5)
        XCTAssertEqual(results.map(\.title), ["Swift 6.2 Released", "Swift 6.2 thread"])
        XCTAssertEqual(results[1].snippet, "")
        let request = try XCTUnwrap(api.sent.first)
        XCTAssertEqual(request.method, .post)
        XCTAssertEqual(request.url, KagiProvider.endpoint)
        XCTAssertEqual(request.headers["Authorization"], "Bearer kg-secret")
        let body = try XCTUnwrap(request.body)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(json["query"] as? String, "swift 6.2 release")
        XCTAssertEqual(json["limit"] as? Int, 5)
    }

    func testRejectedKeyAndRemovedKey() async throws {
        let keys = MemoryKeyStore(["brave": "old"])
        let (service, api, _, _) = make(keys: keys)
        try await service.setEnabled("brave", true)
        api.status = 401
        do { _ = try await service.search("x", provider: "brave"); XCTFail() }
        catch let e as WebLookupError { XCTAssertEqual(e, .keyRejected) }
        try keys.setKey(nil, for: "brave")
        do { _ = try await service.search("x", provider: "brave"); XCTFail() }
        catch let e as WebLookupError { XCTAssertEqual(e, .missingKey("brave")) }
    }

    func testKeyedResultsAreNotReadable() async throws {
        let keys = MemoryKeyStore(["brave": "k"])
        let (service, _, _, _) = make(keys: keys)
        try await service.setEnabled("brave", true)
        let (_, results) = try await service.search("swift", provider: "brave")
        let wikiURL = try XCTUnwrap(results.first { $0.source == "en.wikipedia.org" }?.url)
        do { _ = try await service.read(wikiURL); XCTFail("a Brave result is not read through Wikipedia's allowance") }
        catch let e as WebLookupError { XCTAssertEqual(e, .urlNotFromResults(wikiURL)) }
    }

    func testDefaultProviderFollowsRegistrationOrder() async throws {
        let keys = MemoryKeyStore(["kagi": "k"])
        let (service, _, _, _) = make(keys: keys)
        try await service.setEnabled("kagi", true)
        var d = await service.defaultProvider
        XCTAssertEqual(d, "kagi")
        try await service.setEnabled("wikipedia", true)
        d = await service.defaultProvider
        XCTAssertEqual(d, "wikipedia")
        do { _ = try await service.search("x", provider: "brave"); XCTFail() }
        catch let e as WebLookupError { XCTAssertEqual(e, .providerNotEnabled("brave")) }
    }

    func testPlainText() {
        XCTAssertEqual(WebText.plain("<b>Tom</b> &amp; <i>Jerry</i>&#39;s &lt;3"), "Tom & Jerry's <3")
    }
}
