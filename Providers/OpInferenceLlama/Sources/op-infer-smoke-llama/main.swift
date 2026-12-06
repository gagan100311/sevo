// op-infer-smoke (llama.cpp): loads each GGUF model and asks for one schema-constrained tool call.
// Usage: op-infer-smoke-llama [MODEL.gguf ...]
// Without arguments it runs every .gguf under $OP_MODELS_DIR/gguf
// (default: ../../../models/gguf relative to the current directory).
// Prints one JSON line per model.
import Foundation
import OpCore
import OpInference
import OpInferenceLlama

setvbuf(stdout, nil, _IOLBF, 0)

var models = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0) }
if models.isEmpty {
    let root = Smoke.modelsRoot().appending(path: "gguf")
    let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
    while let url = enumerator?.nextObject() as? URL {
        if url.pathExtension == "gguf" { models.append(url) }
    }
    models.sort { $0.path < $1.path }
}
if models.isEmpty {
    FileHandle.standardError.write(Data("no GGUF models found\n".utf8))
    exit(2)
}
if let status = Smoke.runChildrenIfNeeded(models: models) { exit(status) }

let model = models[0]
let id = Smoke.modelID(for: model)
do {
    let loadStart = ContinuousClock.now
    let provider = try LlamaInferenceProvider.load(path: model, id: id)
    let loadMs = LlamaInferenceProvider.ms(ContinuousClock.now - loadStart)
    let result = try await provider.generateMeasured(Smoke.request)
    let decodeMs = result.totalMs - result.timeToFirstTokenMs
    let tokensPerSecond =
        decodeMs > 0 ? Double(max(result.generatedTokens - 1, 0)) / (decodeMs / 1000) : 0
    let memory = Smoke.peakMemoryMB()
    print(Smoke.jsonLine([
        "model": .string(id),
        "provider": .string("llama.cpp"),
        "load_ms": Smoke.round1(loadMs),
        "ttft_ms": Smoke.round1(result.timeToFirstTokenMs),
        "total_ms": Smoke.round1(result.totalMs),
        "tokens": .number(Double(result.generatedTokens)),
        "tokens_per_s": Smoke.round1(tokensPerSecond),
        "peak_rss_mb": Smoke.round1(memory.rss),
        "peak_footprint_mb": Smoke.round1(memory.footprint),
        "output": result.output,
    ]))
} catch {
    print(Smoke.jsonLine([
        "model": .string(id), "provider": .string("llama.cpp"), "error": .string("\(error)"),
    ]))
    exit(1)
}
