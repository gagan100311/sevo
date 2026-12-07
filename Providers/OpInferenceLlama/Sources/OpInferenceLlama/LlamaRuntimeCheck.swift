import Foundation
import OpCore
import llama

/// Checks that llama.cpp works in the current process without a model: llama.framework
/// loads, its backends register, and a GPU (Metal) backend initialises.
/// The packaged app runs this from `OpMac --check-runtimes` to prove the bundle is complete.
public enum LlamaRuntimeCheck {
    public static func run() -> OpCore.JSONValue {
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
        return .object([
            "runtime": .string("llama.cpp"),
            "devices": .array(devices),
            "ok": .bool(gpuReady),
        ])
    }
}
