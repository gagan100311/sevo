// swift-tools-version: 6.0
// OpMac: the macOS app shell (M1). Separate package so the root package stays
// buildable on Linux and Windows. Depends on the core by path; the repository
// folder must be named "sevo" (SwiftPM identifies path packages by folder name).
import PackageDescription

let package = Package(
    name: "OpMac",
    platforms: [.macOS("26.0")],
    dependencies: [
        .package(path: "../.."),
        // Local inference runtimes (M3 providers). The app must be built with xcodebuild
        // (scripts/make-app.sh): `swift build` compiles but does not produce MLX's Metal library.
        .package(path: "../../Providers/OpInferenceMLX"),
        .package(path: "../../Providers/OpInferenceLlama"),
        // Auto-updates for the direct-download edition (Gagan, 2026-12-07). Gated by the app:
        // see UpdateController.swift and docs/network-boundary.md. Pinned; recorded in third_party/.
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1"),
    ],
    targets: [
        .executableTarget(
            name: "OpMac",
            dependencies: [
                .product(name: "OpCore", package: "sevo"),
                .product(name: "OpStorage", package: "sevo"),
                .product(name: "OpNetwork", package: "sevo"),
                .product(name: "OpCompute", package: "sevo"),
                .product(name: "OpSafety", package: "sevo"),
                .product(name: "OpAgent", package: "sevo"),
                .product(name: "OpTools", package: "sevo"),
                .product(name: "OpDocuments", package: "sevo"),
                .product(name: "OpSkills", package: "sevo"),
                .product(name: "OpJournal", package: "sevo"),
                .product(name: "OpKnowledge", package: "sevo"),
                .product(name: "OpRecovery", package: "sevo"),
                .product(name: "OpWeb", package: "sevo"),
                .product(name: "OpInference", package: "sevo"),
                .product(name: "OpInferenceRemote", package: "sevo"),
                .product(name: "OpInferenceMLX", package: "OpInferenceMLX"),
                .product(name: "OpInferenceLlama", package: "OpInferenceLlama"),
                .product(name: "OpSpeechWhisper", package: "OpInferenceLlama"),
                .product(name: "OpVoice", package: "sevo"),
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)],
            // Embedded frameworks (Sparkle, llama) live in Contents/Frameworks. make-app.sh also
            // adds this rpath if a toolchain leaves it out.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        )
    ]
)
