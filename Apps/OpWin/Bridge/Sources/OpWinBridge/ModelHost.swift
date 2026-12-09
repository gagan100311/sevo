import Foundation
import OpCore
import OpInference
import OpNetwork
#if canImport(OpInferenceLlama)
import OpInferenceLlama
#endif

/// The planner model on Windows, as the Mac's ModelHost: loaded on the first request that needs
/// it, unloaded after 10 minutes without one. Windows has no MLX, so only llama.cpp (GGUF) entries
/// of the catalogue count. Models live in <data folder>\Models\<id>\, the Mac's layout, and are read
/// from disk only (downloads go through NetworkGate, in Settings or the first run).
final class ModelHost: @unchecked Sendable {
    static let shared = ModelHost()
    static let idleSeconds: TimeInterval = 600
    static let runtime = "llama.cpp"

    private let lock = NSLock()
    private var provider: (any InferenceProvider)?
    private var loadedID: String?
    private var lastUse = Date.distantPast
    private var unloadTimer: DispatchSourceTimer?

    /// The bundled catalogue (models.v0.json next to the exe; op_configure says where).
    var catalogue: ModelCatalogue?

    /// The catalogue's llama.cpp models, in catalogue order. The first is the Windows default
    /// (the catalogue's default is MLX, a Mac-only format; its GGUF sibling comes first).
    var windowsModels: [ModelCatalogue.Model] { catalogue?.models.filter { $0.runtime == Self.runtime } ?? [] }
    var defaultModel: ModelCatalogue.Model? { windowsModels.first }

    static func modelsFolder(_ data: URL) -> URL { data.appendingPathComponent("Models", isDirectory: true) }

    /// The default model when installed, else the first installed one.
    func installedModel(data: URL) -> ModelCatalogue.Model? {
        let root = Self.modelsFolder(data)
        if let d = defaultModel, ModelCatalogue.isInstalled(d, in: root) { return d }
        return windowsModels.first { ModelCatalogue.isInstalled($0, in: root) }
    }

    var isLoaded: Bool { lock.withLock { provider != nil } }

    func provider(data: URL) throws -> (any InferenceProvider)? {
        guard let model = installedModel(data: data) else { return nil }
        if let loaded = lock.withLock({ loadedID == model.id ? provider : nil }) {
            touch()
            return loaded
        }
        guard let gguf = model.files.first(where: { $0.path.hasSuffix(".gguf") }) else { throw HostError.noGGUF(model.id) }
        let path = Self.modelsFolder(data).appendingPathComponent(model.id).appendingPathComponent(gguf.path)
        let loaded = try Self.load(path: path, id: model.id)
        lock.withLock {
            provider = loaded
            loadedID = model.id
        }
        touch()
        return loaded
    }

    static func load(path: URL, id: String) throws -> any InferenceProvider {
        #if canImport(OpInferenceLlama)
        return try LlamaInferenceProvider.load(path: path, id: id)
        #else
        throw HostError.noRuntime
        #endif
    }

    /// llama.cpp's backends without a model: loads, registers CPU (and Vulkan when a driver is there).
    static func runtimeCheck() -> JSONValue {
        #if canImport(OpInferenceLlama)
        return LlamaRuntimeCheck.run()
        #else
        return .object(["runtime": .string(runtime), "ok": .bool(false), "error": .string(HostError.noRuntime.description)])
        #endif
    }

    /// Restarts the idle countdown.
    func touch() {
        lock.withLock {
            lastUse = Date()
            unloadTimer?.cancel()
            let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            timer.schedule(deadline: .now() + Self.idleSeconds)
            timer.setEventHandler { [weak self] in self?.unload() }
            timer.resume()
            unloadTimer = timer
        }
    }

    func unload() {
        lock.withLock {
            provider = nil
            loadedID = nil
            unloadTimer?.cancel()
            unloadTimer = nil
        }
    }

    enum HostError: Error, CustomStringConvertible {
        case noGGUF(String), noRuntime
        var description: String {
            switch self {
            case .noGGUF(let id): "The catalogue entry \(id) has no .gguf file."
            case .noRuntime: "This build has no model runtime (llama.cpp is linked only into the Windows app)."
            }
        }
    }
}
