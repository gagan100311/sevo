import Foundation
import MLX
import MLXGuidedGeneration
import MLXLLM
import MLXLMCommon
import OpCore
import OpInference
import Tokenizers

/// Timings and output of one constrained generation.
public struct MLXGenerationResult: Sendable {
    public var output: OpCore.JSONValue
    public var text: String
    public var generatedTokens: Int
    /// From the start of `generate` to the first emitted text (includes schema compile and prefill).
    public var timeToFirstTokenMs: Double
    public var totalMs: Double
}

public enum MLXProviderError: Error, CustomStringConvertible {
    case invalidSchema(String)
    case outputNotJSON(String)

    public var description: String {
        switch self {
        case .invalidSchema(let message): "invalid output schema: \(message)"
        case .outputNotJSON(let text): "constrained output did not parse as JSON: \(text)"
        }
    }
}

/// Runs a local MLX model from a directory (config.json, safetensors, tokenizer files).
/// Every generation is constrained to the request's JSON Schema by MLXGuidedGeneration
/// (xgrammar), so the model can only emit output that matches it. No network access:
/// the model is read from disk only.
public final class MLXInferenceProvider: InferenceProvider, @unchecked Sendable {
    /// Frees MLX's buffer cache (call after dropping the last provider).
    public static func releaseCachedMemory() { MLX.Memory.clearCache() }

    public let id: String
    public let capabilities: ProviderCapabilities
    public let directory: URL

    private let container: ModelContainer
    private let grammarTokenizer: GrammarTokenizer
    private let biases: TokenBiases

    private init(
        id: String, directory: URL, container: ModelContainer, grammarTokenizer: GrammarTokenizer,
        biases: TokenBiases, capabilities: ProviderCapabilities
    ) {
        self.biases = biases
        self.id = id
        self.directory = directory
        self.container = container
        self.grammarTokenizer = grammarTokenizer
        self.capabilities = capabilities
    }

    /// Loads the model in `directory`. `id` defaults to the directory name.
    public static func load(directory: URL, id: String? = nil) async throws -> MLXInferenceProvider {
        let container = try await loadModelContainer(
            from: directory, using: LocalTokenizerLoader())
        let (grammarTokenizer, biases) = try await container.perform {
            (context: ModelContext) -> (GrammarTokenizer, TokenBiases) in
            let tokenizer = context.tokenizer
            let vocab = TokenizerVocabExtractor.extractForGrammar(from: tokenizer)
            let grammarTokenizer = try GrammarTokenizer(
                vocab: vocab.vocab, vocabType: vocab.vocabType,
                eosTokenId: Int32(tokenizer.eosTokenId ?? 0))
            // Same biases MLXFoundationModels uses: discourage whitespace runs and
            // steer toward closing tokens near the token budget, so a model that
            // has painted itself into a corner still finishes valid JSON.
            let whitespace = WhitespaceTokenBias.compute(tokenizer: tokenizer)
            let biases = TokenBiases(
                closing: ClosingTokenBias.compute(
                    tokenizer: tokenizer, eosTokenId: tokenizer.eosTokenId),
                whitespace: whitespace.bias, whitespaceTokenIDs: whitespace.tokenIDs)
            return (grammarTokenizer, biases)
        }
        let capabilities = ProviderCapabilities(
            constrainedOutput: true,
            maxContextTokens: Self.contextLength(directory: directory),
            residentMemoryBytes: Self.weightBytes(directory: directory))
        return MLXInferenceProvider(
            id: id ?? directory.lastPathComponent, directory: directory, container: container,
            grammarTokenizer: grammarTokenizer, biases: biases, capabilities: capabilities)
    }

    public func generate(_ request: GenerationRequest) async throws -> OpCore.JSONValue {
        try await generateMeasured(request).output
    }

    public func generateMeasured(_ request: GenerationRequest) async throws -> MLXGenerationResult {
        // xgrammar emits properties in the order written: required order first, so the model
        // names the tool before writing its arguments (SchemaText).
        let schema = SchemaText.ordered(request.outputSchema)
        let prompt = request.prompt
        let maxTokens = request.maxTokens
        let grammarTokenizer = self.grammarTokenizer
        let biases = self.biases

        let (text, tokens, ttft, total) = try await container.perform {
            (context: ModelContext) async throws -> (String, Int, Double, Double) in
            let clock = ContinuousClock()
            let start = clock.now
            let constraint: GrammarConstraint
            do {
                constraint = try GrammarConstraint(
                    tokenizer: grammarTokenizer, jsonSchema: schema, fastForward: true,
                    hostTokenizer: context.tokenizer)
            } catch {
                throw MLXProviderError.invalidSchema("\(error)")
            }
            // Thinking is disabled: the grammar forces the answer to start with JSON.
            let input = try await context.processor.prepare(
                input: UserInput(prompt: prompt, additionalContext: ["enable_thinking": false]))
            let reserve = CompletionReserve.estimate(
                schemaJSON: schema, tokenizer: context.tokenizer)
            var text = ""
            var firstTokenAt: ContinuousClock.Instant?
            let debug = ProcessInfo.processInfo.environment["OP_INFER_DEBUG"] != nil
            let count = try GuidedGenerationLoop.run(
                input: input, context: context, constraint: constraint, maxTokens: maxTokens,
                vocabSize: grammarTokenizer.vocabSize, completionReserve: reserve,
                closingBias: biases.closing, whitespaceBias: biases.whitespace,
                whitespaceTokenIDs: biases.whitespaceTokenIDs
            ) { delta in
                if firstTokenAt == nil { firstTokenAt = clock.now }
                text += delta
                if debug { FileHandle.standardError.write(Data(delta.utf8)) }
                return true
            }
            let end = clock.now
            return (
                text, count, Self.ms((firstTokenAt ?? end) - start), Self.ms(end - start)
            )
        }

        guard let data = text.data(using: .utf8),
            let output = try? JSONDecoder().decode(OpCore.JSONValue.self, from: data)
        else { throw MLXProviderError.outputNotJSON(text) }
        return MLXGenerationResult(
            output: output, text: text, generatedTokens: tokens, timeToFirstTokenMs: ttft,
            totalMs: total)
    }

    public static func ms(_ duration: Duration) -> Double {
        let c = duration.components
        return Double(c.seconds) * 1000 + Double(c.attoseconds) / 1e15
    }

    private static func contextLength(directory: URL) -> Int {
        guard let data = try? Data(contentsOf: directory.appending(path: "config.json")),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return 0 }
        let text = object["text_config"] as? [String: Any]
        return (object["max_position_embeddings"] as? Int)
            ?? (text?["max_position_embeddings"] as? Int) ?? 0
    }

    private static func weightBytes(directory: URL) -> Int {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.filter { $0.pathExtension == "safetensors" }.reduce(0) {
            $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }
}

/// Loads a swift-transformers tokenizer from the model directory (no Hub download).
struct LocalTokenizerLoader: MLXLMCommon.TokenizerLoader {
    func load(from directory: URL) async throws -> any MLXLMCommon.Tokenizer {
        TokenizerBridge(try await AutoTokenizer.from(modelFolder: directory))
    }
}

struct TokenizerBridge: MLXLMCommon.Tokenizer {
    let upstream: any Tokenizers.Tokenizer

    init(_ upstream: any Tokenizers.Tokenizer) { self.upstream = upstream }

    func encode(text: String, addSpecialTokens: Bool) -> [Int] {
        upstream.encode(text: text, addSpecialTokens: addSpecialTokens)
    }
    func decode(tokenIds: [Int], skipSpecialTokens: Bool) -> String {
        upstream.decode(tokens: tokenIds, skipSpecialTokens: skipSpecialTokens)
    }
    func convertTokenToId(_ token: String) -> Int? { upstream.convertTokenToId(token) }
    func convertIdToToken(_ id: Int) -> String? { upstream.convertIdToToken(id) }
    var bosToken: String? { upstream.bosToken }
    var eosToken: String? { upstream.eosToken }
    var unknownToken: String? { upstream.unknownToken }

    func applyChatTemplate(
        messages: [[String: any Sendable]], tools: [[String: any Sendable]]?,
        additionalContext: [String: any Sendable]?
    ) throws -> [Int] {
        do {
            return try upstream.applyChatTemplate(
                messages: messages, tools: tools, additionalContext: additionalContext)
        } catch Tokenizers.TokenizerError.missingChatTemplate {
            throw MLXLMCommon.TokenizerError.missingChatTemplate
        }
    }
}

struct TokenBiases: @unchecked Sendable {
    let closing: MLXArray
    let whitespace: MLXArray
    let whitespaceTokenIDs: Set<Int>
}
