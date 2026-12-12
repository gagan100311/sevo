// swift-tools-version: 6.0
// OpWinBridge: the shared Swift core as a DLL with a small C interface, so the
// C# WinUI 3 shell (../Shell) can call it. All decisions stay in Swift: the shell
// only shows UI and passes requests through. Builds on Windows, Linux and macOS.
// Depends on the core by path; the repository folder must be named "sevo".
import PackageDescription

// llama.cpp (the planner model's runtime) is linked only on Windows, from the same release as the
// Mac's: run scripts/fetch_llama_windows.py first. Elsewhere the bridge builds without a runtime
// (Linux CI tests everything else), and ModelHost reports that.
#if os(Windows)
let runtimePackages: [Package.Dependency] = [.package(path: "../../../Providers/OpInferenceLlama")]
let runtimeProducts: [Target.Dependency] = [
    .product(name: "OpInferenceLlama", package: "OpInferenceLlama"),
    .product(name: "OpSpeechWhisper", package: "OpInferenceLlama"),
]
#else
let runtimePackages: [Package.Dependency] = []
let runtimeProducts: [Target.Dependency] = []
#endif

let package = Package(
    name: "OpWinBridge",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "OpWinBridge", type: .dynamic, targets: ["OpWinBridge"]),
    ],
    dependencies: [.package(path: "../../..")] + runtimePackages,
    targets: [
        .target(
            name: "OpWinBridge",
            dependencies: [
                .product(name: "OpCore", package: "sevo"),
                .product(name: "OpSafety", package: "sevo"),
                .product(name: "OpStorage", package: "sevo"),
                .product(name: "OpJournal", package: "sevo"),
                .product(name: "OpRecovery", package: "sevo"),
                .product(name: "OpTools", package: "sevo"),
                .product(name: "OpDocuments", package: "sevo"),
                .product(name: "OpSkills", package: "sevo"),
                .product(name: "OpInference", package: "sevo"),
                .product(name: "OpCompute", package: "sevo"),
                .product(name: "OpAgent", package: "sevo"),
                .product(name: "OpNetwork", package: "sevo"),
                .product(name: "OpKnowledge", package: "sevo"),
                .product(name: "OpVoice", package: "sevo"),
                .product(name: "OpInferenceRemote", package: "sevo"),
            ] + runtimeProducts,
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "OpWinBridgeTests",
            dependencies: [
                "OpWinBridge",
                .product(name: "OpCore", package: "sevo"),
                .product(name: "OpInference", package: "sevo"),
                .product(name: "OpVoice", package: "sevo"),
                .product(name: "OpNetwork", package: "sevo"),
                .product(name: "OpInferenceRemote", package: "sevo"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
