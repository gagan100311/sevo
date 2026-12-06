import OpCore

/// What a provider can do. Every provider must support schema-constrained output,
/// so a model can only emit valid tool calls.
public struct ProviderCapabilities: Sendable, Hashable {
    public var constrainedOutput: Bool
    public var maxContextTokens: Int
    public var residentMemoryBytes: Int

    public init(constrainedOutput: Bool, maxContextTokens: Int, residentMemoryBytes: Int) {
        self.constrainedOutput = constrainedOutput
        self.maxContextTokens = maxContextTokens
        self.residentMemoryBytes = residentMemoryBytes
    }
}

public struct GenerationRequest: Sendable, Hashable {
    public var prompt: String
    /// JSON Schema the output must satisfy.
    public var outputSchema: JSONValue
    public var maxTokens: Int

    public init(prompt: String, outputSchema: JSONValue, maxTokens: Int = 512) {
        self.prompt = prompt
        self.outputSchema = outputSchema
        self.maxTokens = maxTokens
    }
}

/// One interface, independent of runtime. MLX and llama.cpp providers arrive in M3.
public protocol InferenceProvider: Sendable {
    var id: String { get }
    var capabilities: ProviderCapabilities { get }
    func generate(_ request: GenerationRequest) async throws -> JSONValue
}
