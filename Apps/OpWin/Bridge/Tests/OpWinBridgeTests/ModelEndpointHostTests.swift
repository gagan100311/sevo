import Foundation
import XCTest
import OpCore
import OpNetwork
@testable import OpWinBridge

/// Bridge 0.8: the network model provider's settings, consent, test gate and gate rule.
/// Nothing here reaches a server: the address is a private one nobody answers on in CI, and
/// the tests check what happens before and around requests.
final class ModelEndpointHostTests: XCTestCase {
    var data = ""

    override func setUpWithError() throws {
        data = FileManager.default.temporaryDirectory.appendingPathComponent("opwin-endpoint-\(UUID().uuidString)").path
        ModelEndpointHost.shared.secrets = MemorySecretStore()
        XCTAssertEqual(try parse(Bridge.open(directory: data))["ok"] as? Bool, true)
    }

    override func tearDown() {
        _ = Bridge.endpointRemove()
        try? FileManager.default.removeItem(atPath: data)
    }

    private func parse(_ json: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    private func endpoint(_ json: String) throws -> [String: Any] {
        let reply = try parse(json)
        XCTAssertEqual(reply["ok"] as? Bool, true, "\(reply)")
        return try XCTUnwrap(reply["endpoint"] as? [String: Any])
    }

    func testSaveNeedsConsentAndAPrivateAddress() throws {
        let noConsent = try parse(Bridge.endpointSave(json: #"{"name":"NAS","address":"http://192.168.1.20:8080/v1","consent":false}"#))
        XCTAssertEqual(noConsent["ok"] as? Bool, false)
        let publicAddress = try parse(Bridge.endpointSave(json: #"{"name":"x","address":"https://8.8.8.8/v1","consent":true}"#))
        XCTAssertEqual(publicAddress["ok"] as? Bool, false)
        XCTAssertTrue((publicAddress["error"] as? String)?.contains("own network") == true)
        XCTAssertNil(try endpoint(Bridge.endpointGet())["endpoint"])
    }

    func testSavedEndpointIsNotUsableUntilATestPasses() throws {
        let saved = try endpoint(Bridge.endpointSave(json: #"{"name":"NAS","address":"http://192.168.1.20:8080/v1","model":"qwen3-32b","apiKey":"k-123","consent":true}"#))
        XCTAssertEqual(saved["consent"] as? Bool, true)
        XCTAssertEqual(saved["usable"] as? Bool, false)
        XCTAssertEqual(saved["encrypted"] as? Bool, false)
        XCTAssertEqual(saved["hasKey"] as? Bool, true)
        XCTAssertEqual((saved["endpoint"] as? [String: Any])?["model"] as? String, "qwen3-32b")
        // "Use for tasks" stays off without a passing test, and no provider is handed out.
        XCTAssertEqual(try endpoint(Bridge.endpointSetActive(true))["active"] as? Bool, false)
        XCTAssertNil(ModelEndpointHost.shared.providerInUse())
        XCTAssertNil(try endpoint(Bridge.endpointGet())["inUse"])
        // The key is never in the reply.
        XCTAssertFalse(Bridge.endpointGet().contains("k-123"))
    }

    func testGateRuleFollowsTheEndpoint() async throws {
        _ = try endpoint(Bridge.endpointSave(json: #"{"name":"NAS","address":"http://192.168.1.20:8080/v1","consent":true}"#))
        let gate = try XCTUnwrap(NetworkHost.shared.currentGate)
        var rules = await gate.policy.modelEndpoints
        XCTAssertEqual(rules["lan"], ModelEndpointRule(host: "192.168.1.20", port: 8080, contentConsent: true))
        _ = try endpoint(Bridge.endpointRemove())
        rules = await gate.policy.modelEndpoints
        XCTAssertTrue(rules.isEmpty)
    }

    func testSettingsSurviveReopen() throws {
        _ = try endpoint(Bridge.endpointSave(json: #"{"name":"NAS","address":"http://nas.local:11434/v1","model":"llama3","timeoutSeconds":600,"allowTailscale":true,"consent":true}"#))
        _ = Bridge.open(directory: data)
        let view = try endpoint(Bridge.endpointGet())
        let e = try XCTUnwrap(view["endpoint"] as? [String: Any])
        XCTAssertEqual(e["name"] as? String, "NAS")
        XCTAssertEqual(e["baseURL"] as? String, "http://nas.local:11434/v1")
        XCTAssertEqual(e["timeoutSeconds"] as? Double, 600)
        XCTAssertEqual(e["allowTailscale"] as? Bool, true)
        XCTAssertEqual(view["consent"] as? Bool, true)
    }

    func testOfflineTestFailsWithoutAnyRequest() throws {
        _ = try endpoint(Bridge.endpointSave(json: #"{"name":"NAS","address":"http://192.168.1.20:8080/v1","consent":true}"#))
        _ = Bridge.setOffline(true)
        defer { _ = Bridge.setOffline(false) }
        let view = try endpoint(Bridge.endpointTest())
        let test = try XCTUnwrap(view["lastTest"] as? [String: Any])
        XCTAssertEqual(test["passed"] as? Bool, false)
        XCTAssertEqual(test["failedStep"] as? String, "listModels")
        XCTAssertTrue((test["message"] as? String)?.contains("offline") == true)
    }
}
