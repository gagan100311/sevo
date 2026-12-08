import Foundation
import OpCore
import llama
#if os(Windows)
import WinSDK
#endif

/// The Windows build keeps each backend in its own DLL (ggml-cpu-<instruction set>.dll,
/// ggml-vulkan.dll) and registers none until asked: load them from the folder llama.dll was loaded
/// from (next to OpWin.exe in the app; the vendor folder in tests, where the exe is elsewhere).
/// ggml picks the best CPU variant for this processor, and skips Vulkan when no Vulkan driver is
/// installed. The Mac's xcframework links its backends in, so there is nothing to load.
public enum LlamaBackends {
    private static let once: Void = {
        #if os(Windows)
        if let folder = llamaFolder() {
            ggml_backend_load_all_from_path(folder)
        } else {
            ggml_backend_load_all()
        }
        #endif
    }()

    #if os(Windows)
    /// The folder of the loaded llama.dll, as UTF-8.
    static func llamaFolder() -> String? {
        guard let module = "llama.dll".withCString(encodedAs: UTF16.self, { GetModuleHandleW($0) }) else { return nil }
        var buffer = [WCHAR](repeating: 0, count: 32_768)
        let length = Int(GetModuleFileNameW(module, &buffer, DWORD(buffer.count)))
        guard length > 0, length < buffer.count else { return nil }
        let path = String(decoding: buffer[..<length], as: UTF16.self)
        guard let slash = path.lastIndex(where: { $0 == "\\" || $0 == "/" }) else { return nil }
        return String(path[..<slash])
    }
    #endif

    public static func load() { _ = once }
}

/// Checks that llama.cpp works in the current process without a model: the library
/// loads, its backends register, and (on the Mac) a GPU backend initialises. Windows passes with
/// a CPU backend alone, since many PCs (and CI runners) have no usable GPU; `gpu` says whether one is ready.
/// The packaged apps run this (`OpMac --check-runtimes`, `OpWin --self-test`) to prove the bundle is complete.
public enum LlamaRuntimeCheck {
    public static func run() -> OpCore.JSONValue {
        LlamaBackends.load()
        llama_backend_init()
        var devices: [OpCore.JSONValue] = []
        var gpuReady = false
        for index in 0..<ggml_backend_dev_count() {
            guard let device = ggml_backend_dev_get(index) else { continue }
            let name = String(cString: ggml_backend_dev_name(device))
            let description = String(cString: ggml_backend_dev_description(device))
            let type = ggml_backend_dev_type(device)
            let isGPU = type == GGML_BACKEND_DEVICE_TYPE_GPU || type == GGML_BACKEND_DEVICE_TYPE_IGPU
            var initialised = false
            if isGPU, let backend = ggml_backend_dev_init(device, nil) {
                initialised = true
                ggml_backend_free(backend)
            }
            gpuReady = gpuReady || initialised
            devices.append(.object([
                "name": .string(name),
                "description": .string(description),
                "gpu": .bool(isGPU),
                "initialised": .bool(initialised),
            ]))
        }
        #if os(Windows)
        let ok = !devices.isEmpty
        #else
        let ok = gpuReady
        #endif
        return .object([
            "runtime": .string("llama.cpp"),
            "devices": .array(devices),
            "gpu": .bool(gpuReady),
            "ok": .bool(ok),
        ])
    }
}
