import Foundation
import OpCore
import OpInference
import OpNetwork

public enum RemoteModelError: Error, Sendable, Hashable, CustomStringConvertible {
    /// The gate refused the request (offline, not a private address, ...).
    case blocked(BlockReason)
    /// The server could not be reached or the connection failed.
    case unreachable(String)
    case unauthorized
    case http(status: Int, message: String)
    /// The reply is not an OpenAI-style chat completion.
    case badReply(String)
    /// The token budget ran out before the JSON was complete.
    case incompleteOutput(String)
    case outputNotJSON(String)
    /// Valid JSON that doesn't match the schema: the server is not constraining output.
    case outputOffSchema(text: String, problem: String)

    public var description: String {
        switch self {
        case .blocked(let r): "The request was blocked (\(r.rawValue))."
        case .unreachable(let d): "Couldn't reach the model server: \(d)"
        case .unauthorized: "The model server refused the API key."
        case .http(let status, let message): "The model server answered \(status): \(message)"
        case .badReply(let d): "The model server's reply wasn't a chat completion: \(d)"
        case .incompleteOutput: "The model ran out of tokens before finishing."
        case .outputNotJSON: "The model's reply wasn't JSON."
        case .outputOffSchema(_, let p): "The model's reply didn't match the required format (\(p))."
        }
    }
}

/// One measured generation.
public struct RemoteGenerationResult: Sendable {
    public var output: JSONValue
    public var text: String
    public var promptTokens: Int?
    public var generatedTokens: Int?
    /// Wall time for the request, network included.
    public var totalMs: Double
    /// Server-side timings when the server reports them (llama.cpp `timings`).
    public var serverPromptMs: Double?
    public var serverPredictedMs: Double?
}

/// An `InferenceProvider` for an OpenAI-compatible chat completions endpoint on the user's own
/// network (llama.cpp server, Ollama, LM Studio). Every request goes through `NetworkGate` as
/// `.modelEndpoint(id:)`. Output is constrained with `response_format` json_schema and checked
/// again here, so a server that ignores the schema fails loudly instead of planning freely.
public struct OpenAICompatibleProvider: InferenceProvider {
    public let endpoint: ModelEndpoint
    let gate: NetworkGate
    let apiKey: String?
    let clock: @Sendable () -> ContinuousClock.Instant

    public var id: String { "\(endpoint.id):\(endpoint.model)" }

    public var capabilities: ProviderCapabilities {
        ProviderCapabilities(constrainedOutput: true, maxContextTokens: endpoint.contextTokens ?? 8192, residentMemoryBytes: 0)
    }

    public init(endpoint: ModelEndpoint, gate: NetworkGate, apiKey: String? = nil) {
        self.endpoint = endpoint; self.gate = gate
        self.apiKey = (apiKey?.isEmpty ?? true) ? nil : apiKey
        self.clock = { ContinuousClock.now }
    }

    public func generate(_ request: GenerationRequest) async throws -> JSONValue {
        try await generateMeasured(request).output
    }

    public func generateMeasured(_ request: GenerationRequest) async throws -> RemoteGenerationResult {
        let body = Self.requestBody(model: endpoint.model, prompt: request.prompt, schema: request.outputSchema,
                                    maxTokens: request.maxTokens)
        let started = clock()
        let response = try await send(NetworkRequest(
            endpoint.url("chat/completions"), method: .post, initiator: .modelEndpoint(id: endpoint.id),
            purpose: "Plan step with \(endpoint.name)", headers: headers(json: true), body: body,
            payloadSummary: "prompt, \(request.prompt.count) characters; output schema",
            carriesUserContent: true, timeout: endpoint.timeoutSeconds))
        let elapsed = clock() - started
        let reply = try Self.parseReply(response.body)
        let output = try Self.check(reply.content, schema: request.outputSchema, finishReason: reply.finishReason)
        return RemoteGenerationResult(
            output: output, text: reply.content, promptTokens: reply.promptTokens, generatedTokens: reply.completionTokens,
            totalMs: Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15,
            serverPromptMs: reply.promptMs, serverPredictedMs: reply.predictedMs)
    }

    func headers(json: Bool) -> [String: String] {
        var h: [String: String] = ["Accept": "application/json"]
        if json { h["Content-Type"] = "application/json" }
        if let apiKey { h["Authorization"] = "Bearer \(apiKey)" }
        return h
    }

    /// Sends through the gate and maps failures to `RemoteModelError`. Non-2xx answers throw.
    func send(_ request: NetworkRequest) async throws -> NetworkResponse {
        let response: NetworkResponse
        do {
            response = try await gate.send(request)
        } catch let blocked as NetworkBlocked {
            throw RemoteModelError.blocked(blocked.reason)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw RemoteModelError.unreachable(String(describing: error))
        }
        switch response.status {
        case 200..<300: return response
        case 401, 403: throw RemoteModelError.unauthorized
        default: throw RemoteModelError.http(status: response.status, message: Self.errorMessage(response.body))
        }
    }

    // MARK: - Wire format

    /// The chat completions body. Written by hand so the schema keeps `SchemaText`'s required-first
    /// property order: grammar engines follow the written order (eval v6 finding).
    public static func requestBody(model: String, prompt: String, schema: JSONValue, maxTokens: Int) -> Data {
        let parts = [
            "\"model\":" + jsonString(model),
            "\"messages\":[{\"role\":\"user\",\"content\":" + jsonString(prompt) + "}]",
            "\"temperature\":0",
            "\"max_tokens\":\(maxTokens)",
            "\"stream\":false",
            "\"chat_template_kwargs\":{\"enable_thinking\":false}",
            "\"response_format\":{\"type\":\"json_schema\",\"json_schema\":{\"name\":\"sevo_step\",\"strict\":true,\"schema\":"
                + SchemaText.ordered(schema) + "}}",
        ]
        return Data(("{" + parts.joined(separator: ",") + "}").utf8)
    }

    static func jsonString(_ s: String) -> String {
        let data = (try? JSONEncoder().encode(s)) ?? Data("\"\"".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    struct Reply {
        var content: String
        var finishReason: String?
        var promptTokens: Int?
        var completionTokens: Int?
        var promptMs: Double?
        var predictedMs: Double?
    }

    static func parseReply(_ data: Data) throws -> Reply {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw RemoteModelError.badReply("not a JSON object")
        }
        guard let choices = object["choices"] as? [[String: Any]], let first = choices.first,
              let message = first["message"] as? [String: Any] else {
            throw RemoteModelError.badReply("no choices[0].message")
        }
        // Reasoning (`reasoning_content`) is ignored: only the answer is used.
        guard let content = message["content"] as? String else { throw RemoteModelError.badReply("no message content") }
        let usage = object["usage"] as? [String: Any]
        let timings = object["timings"] as? [String: Any]
        return Reply(content: content, finishReason: first["finish_reason"] as? String,
                     promptTokens: usage?["prompt_tokens"] as? Int, completionTokens: usage?["completion_tokens"] as? Int,
                     promptMs: timings?["prompt_ms"] as? Double, predictedMs: timings?["predicted_ms"] as? Double)
    }

    /// Parses the content as JSON and checks it against the schema. Never repaired by guessing.
    static func check(_ content: String, schema: JSONValue, finishReason: String?) throws -> JSONValue {
        let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) else {
            if finishReason == "length" { throw RemoteModelError.incompleteOutput(content) }
            throw RemoteModelError.outputNotJSON(content)
        }
        if let problem = SchemaCheck.problem(value, schema) {
            throw RemoteModelError.outputOffSchema(text: content, problem: problem)
        }
        return value
    }

    static func errorMessage(_ body: Data) -> String {
        if let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
            if let error = object["error"] as? [String: Any], let message = error["message"] as? String { return String(message.prefix(200)) }
            if let message = object["error"] as? String { return String(message.prefix(200)) }
        }
        return String(String(decoding: body.prefix(200), as: UTF8.self))
    }
}
