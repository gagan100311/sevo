// swift-tools-version: 6.0
// llama.cpp inference provider for OpInference, using the official prebuilt
// llama.xcframework from the ggml-org/llama.cpp GitHub releases (pinned below).
// Kept out of the root package so the portable core never links llama.cpp.
import PackageDescription

let llamaRelease = "b13024"

let package = Package(
    name: "OpInferenceLlama",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "OpInferenceLlama", targets: ["OpInferenceLlama"]),
        .executable(name: "op-infer-smoke-llama", targets: ["op-infer-smoke-llama"]),
    ],
    dependencies: [
        .package(path: "../.."),
    ],
    targets: [
        .binaryTarget(
            name: "llama",
            url: "https://github.com/ggml-org/llama.cpp/releases/download/\(llamaRelease)/llama-\(llamaRelease)-xcframework.zip",
            checksum: "4f1e4db8a592047b1d10dfcc1b3ad696830f579daf9a2253252fe806fb7ad243"
        ),
        .target(
            name: "OpInferenceLlama",
            dependencies: [
                "llama",
                .product(name: "OpCore", package: "sevo"),
                .product(name: "OpInference", package: "sevo"),
            ]
        ),
        .executableTarget(
            name: "op-infer-smoke-llama",
            dependencies: [
                "OpInferenceLlama",
                .product(name: "OpCore", package: "sevo"),
                .product(name: "OpInference", package: "sevo"),
            ]
        ),
        .testTarget(
            name: "OpInferenceLlamaTests",
            dependencies: [
                "OpInferenceLlama",
                .product(name: "OpCore", package: "sevo"),
            ]
        ),
    ],
    swiftLanguageModes: [.v5]
)
