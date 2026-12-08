// swift-tools-version: 6.0
// OpWinBridge: the shared Swift core as a DLL with a small C interface, so the
// C# WinUI 3 shell (../Shell) can call it. All decisions stay in Swift: the shell
// only shows UI and passes requests through. Builds on Windows, Linux and macOS.
// Depends on the core by path; the repository folder must be named "sevo".
import PackageDescription

let package = Package(
    name: "OpWinBridge",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "OpWinBridge", type: .dynamic, targets: ["OpWinBridge"]),
    ],
    dependencies: [.package(path: "../../..")],
    targets: [
        .target(
            name: "OpWinBridge",
            dependencies: [
                .product(name: "OpCore", package: "sevo"),
                .product(name: "OpSafety", package: "sevo"),
                .product(name: "OpStorage", package: "sevo"),
                .product(name: "OpJournal", package: "sevo"),
                .product(name: "OpTools", package: "sevo"),
                .product(name: "OpDocuments", package: "sevo"),
                .product(name: "OpSkills", package: "sevo"),
                .product(name: "OpInference", package: "sevo"),
                .product(name: "OpCompute", package: "sevo"),
                .product(name: "OpAgent", package: "sevo"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "OpWinBridgeTests",
            dependencies: [
                "OpWinBridge",
                .product(name: "OpCore", package: "sevo"),
                .product(name: "OpInference", package: "sevo"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
