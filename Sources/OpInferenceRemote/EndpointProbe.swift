import Foundation
import OpCore
import OpInference
import OpNetwork

/// The Settings "Test" button (docs/design/network-model-provider.md). An endpoint can be chosen
/// for tasks only after a test passes, because `constrainedOutput` must hold for every provider.
public struct EndpointProbe: Sendable {
    public enum Step: String, Sendable, Hashable, Codable {
        case listModels, constrainedOutput
    }

    public struct Result: Sendable, Hashable, Codable {
        public var passed: Bool
        /// The step that failed, when one did.
        public var failedStep: Step?
        public var message: String
        /// Model names the server lists in `/models`.
        public var models: [String]
        /// The model the generation test ran with.
        public var testedModel: String?
        public var roundTripMs: Double?
        /// Context size from llama.cpp's `/props`, when the server has it.
        public var contextTokens: Int?
        /// "llama.cpp b13024", "Ollama 0.13.1", ... when the server says.
        public var serverVersion: String?
    }

    /// Its only valid answer is a value no model writes unprompted.
    public static let probeValue = "zebra-417"
    public static let probeSchema: JSONValue = .object([
        "type": .string("object"),
        "properties": .object(["word": .object(["type": .string("string"), "enum": .array([.string(probeValue)])])]),
        "required": .array([.string("word")]),
        "additionalProperties": .bool(false),
    ])
    static let probePrompt = "Reply with a JSON object that has one key, \"word\", holding any English word you like."

    let gate: NetworkGate
    let apiKey: String?

    public init(gate: NetworkGate, apiKey: String? = nil) {
        self.gate = gate
        self.apiKey = apiKey
    }

    /// Lists the server's models (`GET {base}/models`).
    public func models(_ endpoint: ModelEndpoint) async throws -> [String] {
        let provider = OpenAICompatibleProvider(endpoint: endpoint, gate: gate, apiKey: apiKey)
        let response = try await provider.send(NetworkRequest(
            endpoint.url("models"), initiator: .modelEndpoint(id: endpoint.id),
            purpose: "List models on \(endpoint.name)", headers: provider.headers(json: false), timeout: 15))
        guard let object = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any],
              let data = object["data"] as? [[String: Any]] else {
            throw RemoteModelError.badReply("no data list in /models")
        }
        return data.compactMap { $0["id"] as? String }
    }

    /// Runs the test. When `endpoint.model` is empty, the first listed model is used.
    public func run(_ endpoint: ModelEndpoint) async -> Result {
        var result = Result(passed: false, failedStep: .listModels, message: "", models: [])
        do {
            result.models = try await models(endpoint)
        } catch {
            result.message = Self.describe(error)
            return result
        }
        guard let model = endpoint.model.isEmpty ? result.models.first : endpoint.model else {
            result.message = "The server lists no models."
            return result
        }
        var tested = endpoint
        tested.model = model
        result.testedModel = model
        result.failedStep = .constrainedOutput
        let provider = OpenAICompatibleProvider(endpoint: tested, gate: gate, apiKey: apiKey)
        do {
            let r = try await provider.generateMeasured(GenerationRequest(prompt: Self.probePrompt, outputSchema: Self.probeSchema, maxTokens: 32))
            result.roundTripMs = r.totalMs
            guard r.output == .object(["word": .string(Self.probeValue)]) else {
                result.message = "The server didn't keep to the required format."
                return result
            }
        } catch RemoteModelError.outputOffSchema, RemoteModelError.outputNotJSON {
            result.message = "The server ignores the required output format (response_format json_schema), so Sevo can't use it safely."
            return result
        } catch {
            result.message = Self.describe(error)
            return result
        }
        result.passed = true
        result.failedStep = nil
        result.message = "Works. Replies follow the required format."
        (result.serverVersion, result.contextTokens) = await serverInfo(tested, provider: provider)
        return result
    }

    /// llama.cpp `/props` (build and context size), else Ollama `/api/version`. Best effort.
    func serverInfo(_ endpoint: ModelEndpoint, provider: OpenAICompatibleProvider) async -> (String?, Int?) {
        if let r = try? await provider.send(NetworkRequest(endpoint.rootURL("props"), initiator: .modelEndpoint(id: endpoint.id),
                                                           purpose: "Read server details from \(endpoint.name)",
                                                           headers: provider.headers(json: false), timeout: 15)),
           let object = try? JSONSerialization.jsonObject(with: r.body) as? [String: Any] {
            let build = (object["build_info"] as? String).map { "llama.cpp \($0)" }
            let settings = object["default_generation_settings"] as? [String: Any]
            let ctx = (settings?["n_ctx"] as? Int) ?? (object["n_ctx"] as? Int)
            if build != nil || ctx != nil { return (build, ctx) }
        }
        if let r = try? await provider.send(NetworkRequest(endpoint.rootURL("api/version"), initiator: .modelEndpoint(id: endpoint.id),
                                                           purpose: "Read server details from \(endpoint.name)",
                                                           headers: provider.headers(json: false), timeout: 15)),
           let object = try? JSONSerialization.jsonObject(with: r.body) as? [String: Any],
           let version = object["version"] as? String {
            return ("Ollama \(version)", nil)
        }
        return (nil, nil)
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case RemoteModelError.blocked(.offline): "Sevo is offline. Turn off the Offline switch to test."
        case RemoteModelError.blocked(.notPrivateAddress): "That address isn't on your own network, so Sevo won't connect to it."
        case let e as RemoteModelError: e.description
        default: String(describing: error)
        }
    }
}
