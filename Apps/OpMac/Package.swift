// swift-tools-version: 6.0
// OpMac: the macOS app shell (M1). Separate package so the root package stays
// buildable on Linux and Windows. Depends on the core by path; the repository
// folder must be named "sevo" (SwiftPM identifies path packages by folder name).
import PackageDescription

let package = Package(
    name: "OpMac",
    platforms: [.macOS("26.0")],
    dependencies: [.package(path: "../..")],
    targets: [
        .executableTarget(
            name: "OpMac",
            dependencies: [
                .product(name: "OpCore", package: "sevo"),
                .product(name: "OpStorage", package: "sevo"),
                .product(name: "OpNetwork", package: "sevo"),
                .product(name: "OpCompute", package: "sevo"),
                .product(name: "OpSafety", package: "sevo"),
                .product(name: "OpWeb", package: "sevo"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
