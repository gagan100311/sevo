// swift-tools-version: 6.0
// llama.cpp inference provider for OpInference, using the official prebuilt
// llama.xcframework from the ggml-org/llama.cpp GitHub releases (pinned below).
// Kept out of the root package so the portable core never links llama.cpp.
// On Windows the same release's official win-vulkan-x64 build is used instead: run
// scripts/fetch_llama_windows.py first (headers, DLLs and import libraries in vendor/llama/win-x64).
import PackageDescription

let llamaRelease = "b13024"  // keep RELEASE in scripts/fetch_llama_windows.py in step

#if os(Windows)
let llamaWindows = Context.packageDirectory + "/../../vendor/llama/win-x64"
// A module map over the fetched headers; links llama.lib, ggml.lib and ggml-base.lib.
let llamaTarget: Target = .systemLibrary(name: "llama", path: "Sources/llama-windows")
let llamaLinker: [LinkerSetting] = [.unsafeFlags(["-L", llamaWindows + "/lib"])]
// The smoke tool reads Mach memory counters; the app's runtime check covers Windows.
let smokeProducts: [Product] = []
let smokeTargets: [Target] = []
#else
let llamaTarget: Target = .binaryTarget(
    name: "llama",
    url: "https://github.com/ggml-org/llama.cpp/releases/download/\(llamaRelease)/llama-\(llamaRelease)-xcframework.zip",
    checksum: "4f1e4db8a592047b1d10dfcc1b3ad696830f579daf9a2253252fe806fb7ad243"
)
let llamaLinker: [LinkerSetting] = []
let smokeProducts: [Product] = [.executable(name: "op-infer-smoke-llama", targets: ["op-infer-smoke-llama"])]
let smokeTargets: [Target] = [
    .executableTarget(
        name: "op-infer-smoke-llama",
        dependencies: [
            "OpInferenceLlama",
            .product(name: "OpCore", package: "sevo"),
            .product(name: "OpInference", package: "sevo"),
        ]
    ),
]
#endif

let package = Package(
    name: "OpInferenceLlama",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "OpInferenceLlama", targets: ["OpInferenceLlama"]),
    ] + smokeProducts,
    dependencies: [
        .package(path: "../.."),
    ],
    targets: [
        llamaTarget,
        .target(
            name: "OpInferenceLlama",
            dependencies: [
                "llama",
                .product(name: "OpCore", package: "sevo"),
                .product(name: "OpInference", package: "sevo"),
            ],
            linkerSettings: llamaLinker
        ),
        .testTarget(
            name: "OpInferenceLlamaTests",
            dependencies: [
                "OpInferenceLlama",
                .product(name: "OpCore", package: "sevo"),
            ]
        ),
    ] + smokeTargets,
    swiftLanguageModes: [.v5]
)
