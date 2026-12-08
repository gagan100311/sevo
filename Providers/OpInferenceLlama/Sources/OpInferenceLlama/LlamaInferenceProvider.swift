import Foundation
import OpCore
import OpInference
import llama

/// Timings and output of one constrained generation.
public struct LlamaGenerationResult: Sendable {
    public var output: OpCore.JSONValue
    public var text: String
    public var generatedTokens: Int
    /// From the start of `generate` to the first sampled token (includes grammar setup and prefill).
    public var timeToFirstTokenMs: Double
    public var totalMs: Double
}

public enum LlamaProviderError: Error, CustomStringConvertible {
    case modelLoadFailed(String)
    case contextFailed
    case invalidSchema(String)
    case grammarRejected(String)
    case tokenizeFailed
    case decodeFailed(Int32)
    case incompleteOutput(String)
    case outputNotJSON(String)

    public var description: String {
        switch self {
        case .modelLoadFailed(let path): "could not load GGUF model at \(path)"
        case .contextFailed: "could not create llama context"
        case .invalidSchema(let message): "invalid output schema: \(message)"
        case .grammarRejected(let grammar): "llama.cpp rejected the grammar:\n\(grammar)"
        case .tokenizeFailed: "tokenization failed"
        case .decodeFailed(let code): "llama_process failed with code \(code)"
        case .incompleteOutput(let text): "token budget exhausted before the output was complete: \(text)"
        case .outputNotJSON(let text): "constrained output did not parse as JSON: \(text)"
        }
    }
}

/// Runs a local GGUF model with llama.cpp (Metal). Every generation is constrained to
/// the request's JSON Schema: the schema is converted to GBNF (`JSONSchemaGrammar`)
/// and applied by llama.cpp's grammar sampler, so the model can only emit matching
/// output. Reads the model from disk only; no network access.
///
/// One generation at a time per provider (the llama context is not thread-safe).
public final class LlamaInferenceProvider: InferenceProvider, @unchecked Sendable {
    public let id: String
    public let capabilities: ProviderCapabilities
    public let path: URL

    private let model: OpaquePointer
    private let context: OpaquePointer
    private let vocab: OpaquePointer
    private let lock = NSLock()

    private static let backendInit: Void = {
        if ProcessInfo.processInfo.environment["OP_INFER_DEBUG"] == nil {
            llama_log_set({ _, _, _ in }, nil)
        }
        LlamaBackends.load()
        llama_backend_init()
    }()

    private init(
        id: String, path: URL, model: OpaquePointer, context: OpaquePointer, vocab: OpaquePointer,
        capabilities: ProviderCapabilities
    ) {
        self.id = id
        self.path = path
        self.model = model
        self.context = context
        self.vocab = vocab
        self.capabilities = capabilities
    }

    deinit {
        llama_free(context)
        llama_model_free(model)
    }

    /// Loads a GGUF file. `id` defaults to the file name.
    public static func load(path: URL, id: String? = nil, contextTokens: UInt32 = 4096) throws
        -> LlamaInferenceProvider
    {
        _ = backendInit
        var modelParams = llama_model_default_params()
        modelParams.n_gpu_layers = -1  // all layers on the GPU
        guard let model = llama_model_load_from_file(path.path, modelParams) else {
            throw LlamaProviderError.modelLoadFailed(path.path)
        }
        var contextParams = llama_context_default_params()
        contextParams.n_ctx = contextTokens
        contextParams.n_batch = 2048
        guard let context = llama_init_from_model(model, contextParams) else {
            llama_model_free(model)
            throw LlamaProviderError.contextFailed
        }
        let capabilities = ProviderCapabilities(
            constrainedOutput: true,
            maxContextTokens: Int(contextTokens),
            residentMemoryBytes: Int(llama_model_size(model)))
        return LlamaInferenceProvider(
            id: id ?? path.lastPathComponent, path: path, model: model, context: context,
            vocab: llama_model_get_vocab(model), capabilities: capabilities)
    }

    public func generate(_ request: GenerationRequest) async throws -> OpCore.JSONValue {
        try await generateMeasured(request).output
    }

    public func generateMeasured(_ request: GenerationRequest) async throws -> LlamaGenerationResult {
        try await Task.detached(priority: .userInitiated) { [self] in
            try lock.withLock { try generateLocked(request) }
        }.value
    }

    private func generateLocked(_ request: GenerationRequest) throws -> LlamaGenerationResult {
        let clock = ContinuousClock()
        let start = clock.now
        let grammar: String
        do {
            grammar = try JSONSchemaGrammar.gbnf(for: request.outputSchema)
        } catch {
            throw LlamaProviderError.invalidSchema("\(error)")
        }
        let debug = ProcessInfo.processInfo.environment["OP_INFER_DEBUG"] != nil

        let chain = llama_sampler_chain_init(llama_sampler_chain_default_params())!
        defer { llama_sampler_free(chain) }
        guard let grammarSampler = llama_sampler_init_grammar(vocab, grammar, "root") else {
            throw LlamaProviderError.grammarRejected(grammar)
        }
        llama_sampler_chain_add(chain, grammarSampler)  // the chain owns it
        llama_sampler_chain_add(chain, llama_sampler_init_greedy())

        let promptTokens = try tokenize(formatPrompt(request.prompt))
        llama_memory_clear(llama_get_memory(context), true)
        guard let batch = llama_batch_ext_init(context) else { throw LlamaProviderError.contextFailed }
        defer { llama_batch_ext_free(batch) }

        var position: Int32 = 0
        let chunk = max(1, Int(llama_n_batch(context)))
        for offset in stride(from: 0, to: promptTokens.count, by: chunk) {
            let slice = Array(promptTokens[offset..<min(offset + chunk, promptTokens.count)])
            try decode(batch: batch, tokens: slice, position: &position,
                       wantLogits: offset + slice.count == promptTokens.count)
        }

        var bytes: [UInt8] = []
        var generated = 0
        var firstTokenAt: ContinuousClock.Instant?
        var output: OpCore.JSONValue?
        while generated < request.maxTokens {
            let token = llama_sampler_sample(chain, context, -1)
            if firstTokenAt == nil { firstTokenAt = clock.now }
            generated += 1
            if llama_vocab_is_eog(vocab, token) { break }
            let piece = self.piece(token)
            bytes.append(contentsOf: piece)
            if debug { FileHandle.standardError.write(Data(piece)) }
            // The grammar accepts only one JSON value; stop as soon as it is complete
            // instead of spending a step on the end-of-generation token.
            if piece.contains(UInt8(ascii: "}")) || piece.contains(UInt8(ascii: "]")),
                let value = try? JSONDecoder().decode(OpCore.JSONValue.self, from: Data(bytes))
            {
                output = value
                break
            }
            try decode(batch: batch, tokens: [token], position: &position, wantLogits: true)
        }
        let end = clock.now
        let text = String(decoding: bytes, as: UTF8.self)
        if output == nil {
            guard let value = try? JSONDecoder().decode(OpCore.JSONValue.self, from: Data(bytes))
            else {
                if generated >= request.maxTokens { throw LlamaProviderError.incompleteOutput(text) }
                throw LlamaProviderError.outputNotJSON(text)
            }
            output = value
        }
        return LlamaGenerationResult(
            output: output!, text: text, generatedTokens: generated,
            timeToFirstTokenMs: Self.ms((firstTokenAt ?? end) - start),
            totalMs: Self.ms(end - start))
    }

    /// Formats one user turn with the model's chat template (llama.cpp's built-in
    /// template matcher), falling back to ChatML. Thinking is skipped where the
    /// template supports it: the grammar forces the answer to start with JSON.
    func formatPrompt(_ prompt: String) -> String {
        let template = llama_model_chat_template(model, nil).map { String(cString: $0) }
        var formatted: String?
        "user".withCString { role in
            prompt.withCString { content in
                var message = llama_chat_message(role: role, content: content)
                let capacity = Int32(prompt.utf8.count * 2 + 512)
                var buffer = [CChar](repeating: 0, count: Int(capacity))
                var n = llama_chat_apply_template(template, &message, 1, true, &buffer, capacity)
                if n > capacity {
                    buffer = [CChar](repeating: 0, count: Int(n))
                    n = llama_chat_apply_template(template, &message, 1, true, &buffer, n)
                }
                if n > 0 {
                    formatted = String(decoding: buffer[0..<Int(n)].map { UInt8(bitPattern: $0) },
                                       as: UTF8.self)
                }
            }
        }
        var result = formatted
            ?? "<|im_start|>user\n\(prompt)<|im_end|>\n<|im_start|>assistant\n"
        if let template, template.contains("enable_thinking") || template.contains("/no_think") {
            if !result.hasSuffix("</think>\n\n") { result += "<think>\n\n</think>\n\n" }
        }
        return result
    }

    private func tokenize(_ text: String) throws -> [llama_token] {
        let length = Int32(text.utf8.count)
        var tokens = [llama_token](repeating: 0, count: Int(length) + 16)
        var n = llama_tokenize(vocab, text, length, &tokens, Int32(tokens.count), true, true)
        if n < 0 {
            tokens = [llama_token](repeating: 0, count: Int(-n))
            n = llama_tokenize(vocab, text, length, &tokens, Int32(tokens.count), true, true)
        }
        guard n > 0 else { throw LlamaProviderError.tokenizeFailed }
        return Array(tokens[0..<Int(n)])
    }

    private func piece(_ token: llama_token) -> [UInt8] {
        var buffer = [CChar](repeating: 0, count: 64)
        var n = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
        if n < 0 {
            buffer = [CChar](repeating: 0, count: Int(-n))
            n = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
        }
        return n > 0 ? buffer[0..<Int(n)].map { UInt8(bitPattern: $0) } : []
    }

    private func decode(
        batch: OpaquePointer, tokens: [llama_token], position: inout Int32, wantLogits: Bool
    ) throws {
        llama_batch_ext_clear(batch)
        for (i, token) in tokens.enumerated() {
            let index = llama_batch_ext_add_token(batch, 0, token)
            guard index >= 0 else { throw LlamaProviderError.decodeFailed(index) }
            var pos = position + Int32(i)
            _ = llama_batch_ext_set_pos(batch, index, &pos)
            if wantLogits && i == tokens.count - 1 {
                _ = llama_batch_ext_set_output_logits(batch, index, true)
            }
        }
        let code = llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch)
        guard code == 0 else { throw LlamaProviderError.decodeFailed(code) }
        position += Int32(tokens.count)
    }

    public static func ms(_ duration: Duration) -> Double {
        let c = duration.components
        return Double(c.seconds) * 1000 + Double(c.attoseconds) / 1e15
    }
}
