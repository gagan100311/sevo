// op-infer-smoke (MLX): loads each MLX model and asks for one schema-constrained tool call.
// Usage: op-infer-smoke-mlx [MODEL_DIR ...]
// Without arguments it runs every directory in $OP_MODELS_DIR/mlx
// (default: ../../../models/mlx relative to the current directory).
// Prints one JSON line per model.
import Foundation
import OpCore
import OpInference
import OpInferenceMLX

setvbuf(stdout, nil, _IOLBF, 0)

var models = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0, isDirectory: true) }
if models.isEmpty {
    let root = Smoke.modelsRoot().appending(path: "mlx")
    models = ((try? FileManager.default.contentsOfDirectory(
        at: root, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
        .filter { $0.hasDirectoryPath }
        .sorted { $0.path < $1.path }
}
if models.isEmpty {
    FileHandle.standardError.write(Data("no MLX model directories found\n".utf8))
    exit(2)
}
if let status = Smoke.runChildrenIfNeeded(models: models) { exit(status) }

let model = models[0]
let id = Smoke.modelID(for: model)
do {
    let loadStart = ContinuousClock.now
    let provider = try await MLXInferenceProvider.load(directory: model, id: id)
    let loadMs = MLXInferenceProvider.ms(ContinuousClock.now - loadStart)
    let result = try await provider.generateMeasured(Smoke.request)
    let decodeMs = result.totalMs - result.timeToFirstTokenMs
    let tokensPerSecond =
        decodeMs > 0 ? Double(max(result.generatedTokens - 1, 0)) / (decodeMs / 1000) : 0
    let memory = Smoke.peakMemoryMB()
    print(Smoke.jsonLine([
        "model": .string(id),
        "provider": .string("mlx"),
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
        "model": .string(id), "provider": .string("mlx"), "error": .string("\(error)"),
    ]))
    exit(1)
}
