// swift-tools-version: 6.0
// Shared core for the local-first AI operator. Core packages (OpCore, OpSafety,
// OpSkills, OpStorage) must not import Apple-only frameworks: they also build
// on Linux in CI and are meant to be reused by the Windows edition.
import PackageDescription

// SQLite: the system library on macOS and Linux; the vendored amalgamation on Windows,
// which has no system SQLite to link. OP_VENDORED_SQLITE=1 uses the vendored copy on
// Linux too, so CI can test it there (use a separate --scratch-path).
let vendoredSQLiteOnLinux = Context.environment["OP_VENDORED_SQLITE"] == "1"
let systemSQLitePlatforms: [Platform] = vendoredSQLiteOnLinux ? [.macOS] : [.macOS, .linux]
let vendoredSQLitePlatforms: [Platform] = vendoredSQLiteOnLinux ? [.windows, .linux] : [.windows]

let package = Package(
    name: "Op",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "OpCore", targets: ["OpCore"]),
        .library(name: "OpSafety", targets: ["OpSafety"]),
        .library(name: "OpJournal", targets: ["OpJournal"]),
        .library(name: "OpTools", targets: ["OpTools"]),
        .library(name: "OpSkills", targets: ["OpSkills"]),
        .library(name: "OpStorage", targets: ["OpStorage"]),
        .library(name: "OpInference", targets: ["OpInference"]),
        .library(name: "OpNetwork", targets: ["OpNetwork"]),
        .library(name: "OpWeb", targets: ["OpWeb"]),
        // Deterministic answers (calculator, percentages, loans, units, dates): no model.
        .library(name: "OpCompute", targets: ["OpCompute"]),
        // Eval harness logic (tasks, prompt, origins, scoring, reports). No model runtime.
        .library(name: "OpEvalKit", targets: ["OpEvalKit"]),
    ],
    targets: [
        .target(name: "OpCore"),
        .target(name: "OpJournal", dependencies: ["OpCore"]),
        .target(name: "OpSafety", dependencies: ["OpCore", "OpJournal"]),
        .target(name: "OpTools", dependencies: ["OpCore", "OpSafety", "OpJournal"]),
        .target(name: "OpSkills", dependencies: ["OpCore"]),
        // System SQLite on macOS and Linux (apt: libsqlite3-dev).
        .systemLibrary(
            name: "CSQLite3",
            pkgConfig: "sqlite3",
            providers: [.apt(["libsqlite3-dev"])]
        ),
        // The SQLite amalgamation, unmodified (see Sources/CSQLiteVendored/README.md).
        .target(
            name: "CSQLiteVendored",
            exclude: ["README.md"],
            cSettings: [
                .define("SQLITE_THREADSAFE", to: "1"),
                .define("SQLITE_DQS", to: "0"),
                .define("SQLITE_OMIT_LOAD_EXTENSION"),
                .define("SQLITE_OMIT_DEPRECATED"),
                .define("SQLITE_OMIT_SHARED_CACHE"),
                .define("SQLITE_DEFAULT_MEMSTATUS", to: "0"),
                .define("SQLITE_DEFAULT_WAL_SYNCHRONOUS", to: "1"),
                .define("SQLITE_LIKE_DOESNT_MATCH_BLOBS"),
                .define("SQLITE_ENABLE_MATH_FUNCTIONS"),
            ],
            linkerSettings: [
                .linkedLibrary("m", .when(platforms: [.linux])),
                .linkedLibrary("pthread", .when(platforms: [.linux])),
            ]
        ),
        .target(
            name: "OpStorage",
            dependencies: [
                "OpCore",
                .target(name: "CSQLite3", condition: .when(platforms: systemSQLitePlatforms)),
                .target(name: "CSQLiteVendored", condition: .when(platforms: vendoredSQLitePlatforms)),
            ]
        ),
        .target(name: "OpInference", dependencies: ["OpCore"]),
        .target(name: "OpNetwork", dependencies: ["OpCore"]),
        .target(name: "OpWeb", dependencies: ["OpCore", "OpSafety", "OpJournal", "OpNetwork"]),
        .target(name: "OpCompute"),
        .target(
            name: "OpEvalKit",
            dependencies: ["OpCore", "OpSafety", "OpSkills", "OpInference", "OpCompute"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(name: "OpEvalKitTests", dependencies: ["OpEvalKit"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "OpCoreTests", dependencies: ["OpCore"]),
        .testTarget(name: "OpSafetyTests", dependencies: ["OpSafety", "OpJournal", "OpCore"]),
        .testTarget(name: "OpJournalTests", dependencies: ["OpJournal", "OpCore"]),
        .testTarget(name: "OpToolsTests", dependencies: ["OpTools", "OpSafety", "OpJournal", "OpCore"]),
        .testTarget(name: "OpSkillsTests", dependencies: ["OpSkills"]),
        .testTarget(name: "OpStorageTests", dependencies: ["OpStorage", "OpCore"]),
        .testTarget(name: "OpInferenceTests", dependencies: ["OpInference"]),
        .testTarget(name: "OpNetworkTests", dependencies: ["OpNetwork", "OpCore"]),
        .testTarget(name: "OpWebTests", dependencies: ["OpWeb", "OpSafety", "OpNetwork", "OpCore"]),
        .testTarget(name: "OpComputeTests", dependencies: ["OpCompute"]),
    ]
)
