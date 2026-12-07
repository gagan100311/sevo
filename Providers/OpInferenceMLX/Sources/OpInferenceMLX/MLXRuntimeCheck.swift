import Foundation
import Metal
import MLX
import OpCore

/// Checks that MLX works in the current process without a model: its Metal library
/// (`mlx-swift_Cmlx.bundle/default.metallib`) is found and a small computation runs on the GPU.
/// The packaged app runs this from `OpMac --check-runtimes` to prove the bundle is complete.
public enum MLXRuntimeCheck {
    public static func run() -> OpCore.JSONValue {
        var fields: [String: OpCore.JSONValue] = [
            "runtime": .string("mlx"),
            "metalDevice": .string(MTLCreateSystemDefaultDevice()?.name ?? "none"),
        ]
        do {
            // withError turns MLX's C++ errors (for example "Failed to load the default
            // metallib") into Swift errors instead of a fatal error.
            let value: Float = try withError {
                Device.withDefaultDevice(.gpu) {
                    let a = MLXArray([1, 2, 3, 4] as [Float])
                    let b = (a * a).sum()  // 1 + 4 + 9 + 16
                    eval(b)
                    return b.item(Float.self)
                }
            }
            fields["gpuResult"] = .number(Double(value))
            fields["ok"] = .bool(value == 30)
        } catch {
            fields["ok"] = .bool(false)
            fields["error"] = .string("\(error)")
        }
        return .object(fields)
    }
}
