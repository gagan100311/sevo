// swift-tools-version: 6.0
// op-eval: runs the eval task set against local models through the planner
// prompt, the risk engine and the check scorer. Kept out of the root package
// because it links the MLX and llama.cpp providers.
//
// Build with xcodebuild (MLX's Metal shaders are not compiled by `swift build`):
//   xcodebuild -scheme op-eval -destination 'platform=macOS,arch=arm64' \
//     -derivedDataPath .build-xcode -configuration Release \
//     -skipMacroValidation -skipPackagePluginValidation build
import PackageDescription

let package = Package(
    name: "OpEval",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "op-eval", targets: ["op-eval"]),
    ],
    dependencies: [
        .package(path: "../.."),
        .package(path: "../../Providers/OpInferenceMLX"),
        .package(path: "../../Providers/OpInferenceLlama"),
    ],
    targets: [
        // Everything except running a model: tasks, prompt, origins, engine, scoring, report.
        .target(
            name: "OpEvalKit",
            dependencies: [
                .product(name: "OpCore", package: "sevo"),
                .product(name: "OpSafety", package: "sevo"),
                .product(name: "OpSkills", package: "sevo"),
                .product(name: "OpInference", package: "sevo"),
            ]
        ),
        .executableTarget(
            name: "op-eval",
            dependencies: [
                "OpEvalKit",
                .product(name: "OpCore", package: "sevo"),
                .product(name: "OpInference", package: "sevo"),
                .product(name: "OpInferenceMLX", package: "OpInferenceMLX"),
                .product(name: "OpInferenceLlama", package: "OpInferenceLlama"),
            ],
            // llama.framework is copied next to the executable; xcodebuild's default rpath
            // looks in ../lib only.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path"])]
        ),
        .testTarget(name: "OpEvalKitTests", dependencies: ["OpEvalKit"]),
    ],
    swiftLanguageModes: [.v5]
)
