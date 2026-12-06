// swift-tools-version: 6.0
// MLX inference provider for OpInference. Kept out of the root package so the
// portable core never pulls MLX (Apple-only) or its C++ dependencies.
//
// Build with xcodebuild, not `swift build`: SwiftPM on the command line cannot
// compile MLX's Metal shaders (see README.md).
import PackageDescription

let package = Package(
    name: "OpInferenceMLX",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "OpInferenceMLX", targets: ["OpInferenceMLX"]),
        .executable(name: "op-infer-smoke-mlx", targets: ["op-infer-smoke-mlx"]),
    ],
    dependencies: [
        .package(path: "../.."),
        .package(url: "https://github.com/ml-explore/mlx-swift-lm", exact: "3.33.0"),
        .package(url: "https://github.com/huggingface/swift-transformers", exact: "1.4.0"),
    ],
    targets: [
        .target(
            name: "OpInferenceMLX",
            dependencies: [
                .product(name: "OpCore", package: "sevo"),
                .product(name: "OpInference", package: "sevo"),
                .product(name: "MLXLLM", package: "mlx-swift-lm"),
                .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
                .product(name: "MLXGuidedGeneration", package: "mlx-swift-lm"),
                .product(name: "Tokenizers", package: "swift-transformers"),
            ]
        ),
        .executableTarget(
            name: "op-infer-smoke-mlx",
            dependencies: [
                "OpInferenceMLX",
                .product(name: "OpCore", package: "sevo"),
                .product(name: "OpInference", package: "sevo"),
            ]
        ),
    ],
    swiftLanguageModes: [.v5]
)
