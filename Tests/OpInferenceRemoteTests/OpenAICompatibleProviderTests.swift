import Foundation
import XCTest
import OpCore
import OpInference
import OpNetwork
@testable import OpInferenceRemote

/// A fake model server: answers by path with a handler, records requests.
final class FakeServer: NetworkTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _sent: [NetworkRequest] = []
    var sent: [NetworkRequest] { lock.withLock { _sent } }
    let handler: @Sendable (NetworkRequest) async throws -> NetworkResponse
    init(_ handler: @escaping @Sendable (NetworkRequest) async throws -> NetworkResponse) { self.handler = handler }
    func send(_ request: NetworkRequest) async throws -> NetworkResponse {
        lock.withLock { _sent.append(request) }
        return try await handler(request)
    }
    func download(_ request: NetworkRequest, to file: URL, progress: @escaping @Sendable (Int64) -> Void) async throws -> NetworkResponse {
        NetworkResponse(status: 405)
    }

    static func completion(_ content: String, finish: String = "stop") -> NetworkResponse {
        let object: [String: Any] = [
            "choices": [["index": 0, "message": ["role": "assistant", "content": content, "reasoning_content": "hmm"], "finish_reason": finish]],
            "usage": ["prompt_tokens": 120, "completion_tokens": 9],
            "timings": ["prompt_ms": 40.5, "predicted_ms": 80.25],
        ]
        return NetworkResponse(status: 200, body: try! JSONSerialization.data(withJSONObject: object))
    }

    static let models = NetworkResponse(status: 200, body: Data(#"{"object":"list","data":[{"id":"qwen3-32b","object":"model"},{"id":"other"}]}"#.utf8))
}

func json(_ data: Data?) -> [String: Any] { (try? JSONSerialization.jsonObject(with: data ?? Data())) as? [String: Any] ?? [:] }

final class OpenAICompatibleProviderTests: XCTestCase {
    let endpoint = ModelEndpoint(id: "nas", name: "NAS", baseURL: URL(string: "http://192.168.1.20:8080/v1")!, model: "qwen3-32b",
                                 timeoutSeconds: 120, contextTokens: 32768)

    func gate(_ server: FakeServer, consent: Bool = true, offline: Bool = false, log: MemoryNetworkLog = MemoryNetworkLog()) -> NetworkGate {
        var policy = NetworkPolicy(offline: offline)
        policy.modelEndpoints["nas"] = endpoint.rule(contentConsent: consent)
        return NetworkGate(policy: policy, transport: server, log: log)
    }

    let schema: JSONValue = .object([
        "type": .string("object"),
        "properties": .object([
            "calls": .object(["type": .string("array"), "minItems": .number(1), "items": .object([
                "type": .string("object"),
                "properties": .object(["tool": .object(["type": .string("string"), "enum": .array([.string("file.list"), .string("assistant.reply")])]),
                                       "arguments": .object(["type": .string("object")])]),
                "required": .array([.string("tool"), .string("arguments")]),
            ])]),
        ]),
        "required": .array([.string("calls")]),
    ])

    func testRequestShapeAndReply() async throws {
        let server = FakeServer { _ in FakeServer.completion(#" {"calls":[{"tool":"file.list","arguments":{}}]} "#) }
        let log = MemoryNetworkLog()
        let provider = OpenAICompatibleProvider(endpoint: endpoint, gate: gate(server, log: log), apiKey: "sk-local-123")
        let r = try await provider.generateMeasured(GenerationRequest(prompt: "list my files\n\"quoted\"", outputSchema: schema, maxTokens: 256))
        XCTAssertEqual(r.output, .object(["calls": .array([.object(["tool": .string("file.list"), "arguments": .object([:])])])]))
        XCTAssertEqual(r.generatedTokens, 9)
        XCTAssertEqual(r.promptTokens, 120)
        XCTAssertEqual(r.serverPredictedMs, 80.25)

        let sent = try XCTUnwrap(server.sent.first)
        XCTAssertEqual(sent.url.absoluteString, "http://192.168.1.20:8080/v1/chat/completions")
        XCTAssertEqual(sent.method, .post)
        XCTAssertEqual(sent.initiator, .modelEndpoint(id: "nas"))
        XCTAssertTrue(sent.carriesUserContent)
        XCTAssertEqual(sent.timeout, 120)
        XCTAssertEqual(sent.headers["Authorization"], "Bearer sk-local-123")
        XCTAssertEqual(sent.headers["Content-Type"], "application/json")
        let body = json(sent.body)
        XCTAssertEqual(body["model"] as? String, "qwen3-32b")
        XCTAssertEqual(body["max_tokens"] as? Int, 256)
        XCTAssertEqual(body["temperature"] as? Int, 0)
        XCTAssertEqual(body["stream"] as? Bool, false)
        XCTAssertEqual((body["chat_template_kwargs"] as? [String: Any])?["enable_thinking"] as? Bool, false)
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages[0]["role"] as? String, "user")
        XCTAssertEqual(messages[0]["content"] as? String, "list my files\n\"quoted\"")
        let format = try XCTUnwrap(body["response_format"] as? [String: Any])
        XCTAssertEqual(format["type"] as? String, "json_schema")
        let wrapper = try XCTUnwrap(format["json_schema"] as? [String: Any])
        XCTAssertEqual(wrapper["name"] as? String, "sevo_step")
        XCTAssertEqual(wrapper["strict"] as? Bool, true)
        XCTAssertNotNil(wrapper["schema"] as? [String: Any])

        // The schema keeps required-first order: "tool" is written before "arguments".
        let text = String(decoding: sent.body!, as: UTF8.self)
        let tool = try XCTUnwrap(text.range(of: "\"tool\":{"))
        let arguments = try XCTUnwrap(text.range(of: "\"arguments\":{"))
        XCTAssertLessThan(tool.lowerBound, arguments.lowerBound)

        // The log names the endpoint and summarises, never the prompt or the key.
        let entries = await log.entries
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].initiator, "modelEndpoint:nas")
        XCTAssertEqual(entries[0].purpose, "Plan step with NAS")
        XCTAssertEqual(entries[0].payloadSummary, "prompt, 22 characters; output schema")
        let logged = "\(entries[0])"
        XCTAssertFalse(logged.contains("list my files"))
        XCTAssertFalse(logged.contains("sk-local-123"))
    }

    func testNoKeyNoAuthorizationHeader() async throws {
        let server = FakeServer { _ in FakeServer.completion(#"{"calls":[{"tool":"file.list","arguments":{}}]}"#) }
        _ = try await OpenAICompatibleProvider(endpoint: endpoint, gate: gate(server), apiKey: "").generate(GenerationRequest(prompt: "x", outputSchema: schema))
        XCTAssertNil(server.sent.first?.headers["Authorization"])
    }

    func testOffSchemaReplyIsRefused() async {
        // A server that ignores response_format: valid JSON, invented tool.
        let server = FakeServer { _ in FakeServer.completion(#"{"calls":[{"tool":"shell.run","arguments":{"cmd":"rm -rf ~"}}]}"#) }
        let provider = OpenAICompatibleProvider(endpoint: endpoint, gate: gate(server))
        do {
            _ = try await provider.generate(GenerationRequest(prompt: "x", outputSchema: schema))
            XCTFail("expected a schema error")
        } catch RemoteModelError.outputOffSchema(_, let problem) {
            XCTAssertEqual(problem, "$.calls[0].tool: not one of the allowed values")
        } catch { XCTFail("unexpected \(error)") }
    }

    func testNonJSONAndTruncatedReplies() async {
        for (content, finish, expected) in [("Sure! Here is the plan:", "stop", "outputNotJSON"), (#"{"calls":[{"tool":"fi"#, "length", "incompleteOutput"),
                                            ("```json\n{\"calls\":[]}\n```", "stop", "outputNotJSON")] {
            let server = FakeServer { _ in FakeServer.completion(content, finish: finish) }
            do {
                _ = try await OpenAICompatibleProvider(endpoint: endpoint, gate: gate(server)).generate(GenerationRequest(prompt: "x", outputSchema: schema))
                XCTFail("expected \(expected)")
            } catch let e as RemoteModelError {
                XCTAssertTrue("\(e)".isEmpty == false)
                switch (e, expected) {
                case (.outputNotJSON, "outputNotJSON"), (.incompleteOutput, "incompleteOutput"): break
                default: XCTFail("\(e) is not \(expected)")
                }
            } catch { XCTFail("unexpected \(error)") }
        }
    }

    func testHTTPErrors() async {
        let cases: [(NetworkResponse, RemoteModelError)] = [
            (NetworkResponse(status: 401, body: Data(#"{"error":{"message":"Invalid API Key"}}"#.utf8)), .unauthorized),
            (NetworkResponse(status: 500, body: Data(#"{"error":{"code":500,"message":"model not loaded"}}"#.utf8)), .http(status: 500, message: "model not loaded")),
            (NetworkResponse(status: 404, body: Data("404 page not found".utf8)), .http(status: 404, message: "404 page not found")),
            (NetworkResponse(status: 200, body: Data(#"{"object":"error"}"#.utf8)), .badReply("no choices[0].message")),
        ]
        for (reply, expected) in cases {
            let server = FakeServer { _ in reply }
            do {
                _ = try await OpenAICompatibleProvider(endpoint: endpoint, gate: gate(server)).generate(GenerationRequest(prompt: "x", outputSchema: schema))
                XCTFail("expected \(expected)")
            } catch let e as RemoteModelError { XCTAssertEqual(e, expected) } catch { XCTFail("unexpected \(error)") }
        }
    }

    func testOfflineAndMissingConsentNeverReachTheServer() async {
        let server = FakeServer { _ in FakeServer.completion("{}") }
        for g in [gate(server, offline: true), gate(server, consent: false)] {
            do {
                _ = try await OpenAICompatibleProvider(endpoint: endpoint, gate: g).generate(GenerationRequest(prompt: "x", outputSchema: schema))
                XCTFail("expected a block")
            } catch RemoteModelError.blocked {} catch { XCTFail("unexpected \(error)") }
        }
        XCTAssertTrue(server.sent.isEmpty)
    }

    func testUnreachableServer() async {
        struct Refused: Error {}
        let server = FakeServer { _ in throw Refused() }
        do {
            _ = try await OpenAICompatibleProvider(endpoint: endpoint, gate: gate(server)).generate(GenerationRequest(prompt: "x", outputSchema: schema))
            XCTFail("expected unreachable")
        } catch RemoteModelError.unreachable {} catch { XCTFail("unexpected \(error)") }
    }

    func testCancelStopsTheRequest() async {
        let server = FakeServer { _ in
            try await Task.sleep(for: .seconds(30))
            return FakeServer.completion("{}")
        }
        let provider = OpenAICompatibleProvider(endpoint: endpoint, gate: gate(server))
        let schema = self.schema
        let task = Task { try await provider.generate(GenerationRequest(prompt: "x", outputSchema: schema)) }
        try? await Task.sleep(for: .milliseconds(50))
        task.cancel()
        do { _ = try await task.value; XCTFail("expected cancellation") } catch is CancellationError {} catch { XCTFail("unexpected \(error)") }
    }

    func testCapabilities() {
        let p = OpenAICompatibleProvider(endpoint: endpoint, gate: gate(FakeServer { _ in NetworkResponse(status: 500) }))
        XCTAssertTrue(p.capabilities.constrainedOutput)
        XCTAssertEqual(p.capabilities.maxContextTokens, 32768)
        XCTAssertEqual(p.id, "nas:qwen3-32b")
    }

    // MARK: Endpoint URLs

    func testValidateBaseURL() {
        XCTAssertEqual(try? ModelEndpoint.validate(baseURL: " http://192.168.1.20:8080/v1 ").get().absoluteString, "http://192.168.1.20:8080/v1")
        XCTAssertNotNil(try? ModelEndpoint.validate(baseURL: "http://nas.local:11434/v1").get())
        XCTAssertNotNil(try? ModelEndpoint.validate(baseURL: "https://[fd00::20]:8443/v1").get())
        XCTAssertEqual(ModelEndpoint.validate(baseURL: "https://8.8.8.8/v1"), .failure(.publicAddress))
        XCTAssertEqual(ModelEndpoint.validate(baseURL: "http://100.100.1.1/v1"), .failure(.publicAddress))
        XCTAssertNotNil(try? ModelEndpoint.validate(baseURL: "http://100.100.1.1/v1", allowTailscale: true).get())
        XCTAssertEqual(ModelEndpoint.validate(baseURL: "ftp://192.168.1.2/"), .failure(.scheme))
        XCTAssertEqual(ModelEndpoint.validate(baseURL: "http://me:pw@192.168.1.2/v1"), .failure(.credentials))
        XCTAssertEqual(ModelEndpoint.validate(baseURL: "http://192.168.1.2/v1?key=1"), .failure(.query))
        XCTAssertEqual(ModelEndpoint.validate(baseURL: "192.168.1.2"), .failure(.notAURL))
    }

    func testURLs() {
        var e = endpoint
        XCTAssertEqual(e.url("chat/completions").absoluteString, "http://192.168.1.20:8080/v1/chat/completions")
        XCTAssertEqual(e.rootURL("props").absoluteString, "http://192.168.1.20:8080/props")
        e.baseURL = URL(string: "http://nas.local:11434/v1/")!
        XCTAssertEqual(e.url("models").absoluteString, "http://nas.local:11434/v1/models")
        XCTAssertEqual(e.rootURL("api/version").absoluteString, "http://nas.local:11434/api/version")
        XCTAssertFalse(e.isEncrypted)
    }
}

final class SchemaCheckTests: XCTestCase {
    func v(_ s: String) -> JSONValue { try! JSONDecoder().decode(JSONValue.self, from: Data(s.utf8)) }

    func testKeywords() {
        let schema = v(#"{"type":"object","required":["a"],"additionalProperties":false,"properties":{"a":{"type":"integer"},"b":{"type":["string","null"]},"c":{"const":"x"},"d":{"type":"array","items":{"enum":[1,2]},"minItems":1,"maxItems":2},"e":{"oneOf":[{"type":"string"},{"type":"number"}]},"f":{"anyOf":[{"type":"boolean"},{"type":"null"}]}}}"#)
        XCTAssertNil(SchemaCheck.problem(v(#"{"a":1,"b":null,"c":"x","d":[1,2],"e":"s","f":true}"#), schema))
        XCTAssertEqual(SchemaCheck.problem(v(#"{}"#), schema), "$: missing a")
        XCTAssertEqual(SchemaCheck.problem(v(#"{"a":1.5}"#), schema), "$.a: expected integer")
        XCTAssertEqual(SchemaCheck.problem(v(#"{"a":1,"z":0}"#), schema), "$: unexpected z")
        XCTAssertEqual(SchemaCheck.problem(v(#"{"a":1,"b":3}"#), schema), "$.b: expected one of [\"string\", \"null\"]")
        XCTAssertEqual(SchemaCheck.problem(v(#"{"a":1,"c":"y"}"#), schema), "$.c: not the required constant")
        XCTAssertEqual(SchemaCheck.problem(v(#"{"a":1,"d":[]}"#), schema), "$.d: too few items")
        XCTAssertEqual(SchemaCheck.problem(v(#"{"a":1,"d":[1,2,1]}"#), schema), "$.d: too many items")
        XCTAssertEqual(SchemaCheck.problem(v(#"{"a":1,"d":[3]}"#), schema), "$.d[0]: not one of the allowed values")
        XCTAssertEqual(SchemaCheck.problem(v(#"{"a":1,"e":true}"#), schema), "$.e: matches 0 of oneOf, not exactly one")
        XCTAssertEqual(SchemaCheck.problem(v(#"{"a":1,"f":"no"}"#), schema), "$.f: matches none of anyOf")
    }

    func testPlannerSchemaAcceptsARealPlan() {
        // Same shape as PlannerContract.outputSchema: steps that reference earlier outputs.
        let schema = v(#"{"type":"object","required":["calls"],"properties":{"calls":{"type":"array","items":{"type":"object","required":["tool","arguments"],"properties":{"tool":{"type":"string","enum":["file.readText","file.trash"]},"arguments":{"type":"object"}}}}}}"#)
        XCTAssertNil(SchemaCheck.problem(v(#"{"calls":[{"tool":"file.readText","arguments":{"path":"a"}},{"tool":"file.trash","arguments":{"targets":{"fromStep":"s1","path":"text"}}}]}"#), schema))
    }
}
