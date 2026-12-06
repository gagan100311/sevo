// swift-tools-version: 6.0
// M0 Windows feasibility spike: a console host that links the shared core and
// calls the safety engine. A WinUI shell via swift-winrt is the next step.
import PackageDescription

let package = Package(
    name: "OpWinSpike",
    dependencies: [.package(path: "../..")],
    targets: [
        .executableTarget(
            name: "OpWinSpike",
            dependencies: [
                .product(name: "OpCore", package: "Op"),
                .product(name: "OpSafety", package: "Op"),
            ]
        )
    ]
)
