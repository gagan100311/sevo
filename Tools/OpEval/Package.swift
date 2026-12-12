// swift-tools-version: 6.0
// op-eval: runs the eval task set against local models through the planner
// prompt, the risk engine and the check scorer. Kept out of the root package
// because it links the MLX and llama.cpp providers.
//
// Build with xcodebuild (MLX's Metal shaders are not compiled by `swift build`):
//   xcodebuild -scheme OpEval -destination 'platform=macOS,arch=arm64' \
//     -derivedDataPath .build-xcode -configuration Release \
//     -skipMacroValidation -skipPackagePluginValidation build
import PackageDescription

// On Windows only the llama.cpp provider exists (MLX is Mac-only): run
// scripts/fetch_llama_windows.py first, then `swift build -c release` here.
#if os(Windows)
let mlxPackages: [Package.Dependency] = []
let mlxProducts: [Target.Dependency] = []
let linker: [LinkerSetting] = []
#else
let mlxPackages: [Package.Dependency] = [.package(path: "../../Providers/OpInferenceMLX")]
let mlxProducts: [Target.Dependency] = [.product(name: "OpInferenceMLX", package: "OpInferenceMLX")]
// llama.framework is copied next to the executable; xcodebuild's default rpath looks in ../lib only.
let linker: [LinkerSetting] = [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path"])]
#endif

let package = Package(
    name: "OpEval",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "op-eval", targets: ["op-eval"]),
    ],
    dependencies: [
        .package(path: "../.."),
        .package(path: "../../Providers/OpInferenceLlama"),
    ] + mlxPackages,
    targets: [
        .executableTarget(
            name: "op-eval",
            dependencies: [
                .product(name: "OpEvalKit", package: "sevo"),
                .product(name: "OpEvalExec", package: "sevo"),
                .product(name: "OpKnowledge", package: "sevo"),
                .product(name: "OpKnowledgeEval", package: "sevo"),
                .product(name: "OpCore", package: "sevo"),
                .product(name: "OpInference", package: "sevo"),
                .product(name: "OpInferenceRemote", package: "sevo"),
                .product(name: "OpNetwork", package: "sevo"),
                .product(name: "OpInferenceLlama", package: "OpInferenceLlama"),
            ] + mlxProducts,
            linkerSettings: linker
        ),
    ],
    swiftLanguageModes: [.v5]
)
