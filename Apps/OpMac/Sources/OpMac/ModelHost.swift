import Foundation
import OpInference
import OpInferenceLlama
import OpInferenceMLX
import OpNetwork

/// Loads the planner model on the first task that needs it and unloads it after 10 minutes
/// without a task (M6 design). Models are read from disk only; downloads go through Settings or
/// the first run.
@MainActor
final class ModelHost {
    static let shared = ModelHost()
    static let idleLimit: Duration = .seconds(600)

    private var provider: (any InferenceProvider)?
    private var loadedID: String?
    private var unloadTask: Task<Void, Never>?

    /// The default model when it is installed, else the first installed catalogue model.
    func installedModel() -> ModelCatalogue.Model? {
        let center = NetworkCenter.shared
        guard let catalogue = center.catalogue else { return nil }
        if let d = catalogue.defaultModel, center.isInstalled(d) { return d }
        return catalogue.models.first { center.isInstalled($0) }
    }

    var isLoaded: Bool { provider != nil }

    func provider() async throws -> any InferenceProvider {
        guard let model = installedModel() else { throw HostError.noModel }
        if let provider, loadedID == model.id { keepAlive(); return provider }
        let directory = NetworkCenter.modelsDirectory.appendingPathComponent(model.id)
        let loaded: any InferenceProvider
        switch model.runtime {
        case "mlx":
            loaded = try await MLXInferenceProvider.load(directory: directory, id: model.id)
        case "llama.cpp":
            guard let gguf = model.files.first(where: { $0.path.hasSuffix(".gguf") }) else { throw HostError.noGGUF }
            loaded = try LlamaInferenceProvider.load(path: directory.appendingPathComponent(gguf.path), id: model.id)
        default:
            throw HostError.unknownRuntime(model.runtime)
        }
        provider = loaded
        loadedID = model.id
        keepAlive()
        return loaded
    }

    /// Restarts the idle countdown.
    func keepAlive() {
        unloadTask?.cancel()
        unloadTask = Task { [weak self] in
            try? await Task.sleep(for: Self.idleLimit)
            guard !Task.isCancelled else { return }
            self?.provider = nil
            self?.loadedID = nil
        }
    }

    enum HostError: Error, CustomStringConvertible {
        case noModel, noGGUF, unknownRuntime(String)
        var description: String {
            switch self {
            case .noModel: "No model is installed. Download one in Settings > Models."
            case .noGGUF: "The catalogue entry has no .gguf file."
            case .unknownRuntime(let r): "Unknown model runtime \(r)."
            }
        }
    }
}
