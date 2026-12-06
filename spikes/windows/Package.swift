// swift-tools-version: 6.0
// M0 Windows feasibility spike: a console host that links the shared core and
// calls the safety engine. A WinUI shell via swift-winrt is the next step.
// The path dependency identity is the repo folder name, so clone it as "sevo".
import PackageDescription

let package = Package(
    name: "OpWinSpike",
    dependencies: [.package(path: "../..")],
    targets: [
        .executableTarget(
            name: "OpWinSpike",
            dependencies: [
                .product(name: "OpCore", package: "sevo"),
                .product(name: "OpSafety", package: "sevo"),
            ]
        )
    ]
)
