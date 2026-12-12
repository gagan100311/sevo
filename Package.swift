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
        .library(name: "OpKnowledge", targets: ["OpKnowledge"]),
        .library(name: "OpInference", targets: ["OpInference"]),
        .library(name: "OpNetwork", targets: ["OpNetwork"]),
        // Network model provider: an OpenAI-compatible endpoint on the user's own network, through NetworkGate.
        .library(name: "OpInferenceRemote", targets: ["OpInferenceRemote"]),
        .library(name: "OpWeb", targets: ["OpWeb"]),
        // Deterministic answers (calculator, percentages, loans, units, dates): no model.
        .library(name: "OpCompute", targets: ["OpCompute"]),
        // Eval harness logic (tasks, prompt, origins, scoring, reports). No model runtime.
        .library(name: "OpEvalKit", targets: ["OpEvalKit"]),
        // PDF merge, split, rotate and page counts on a bundled qpdf (all platforms).
        .library(name: "OpDocuments", targets: ["OpDocuments"]),
        .library(name: "OpAgent", targets: ["OpAgent"]),
        .library(name: "OpEvalExec", targets: ["OpEvalExec"]),
        // Folder knowledge evals: the fixture indexed, tasks run through TaskSession (op-eval knowledge).
        .library(name: "OpKnowledgeEval", targets: ["OpKnowledgeEval"]),
        // Recovery Centre core (M7): history, restore plans, recovery.restore, retention.
        .library(name: "OpRecovery", targets: ["OpRecovery"]),
        // Push-to-talk session, spoken replies and voice confirmations (M14). Portable: platforms
        // supply audio capture, speech-to-text and the system voice.
        .library(name: "OpVoice", targets: ["OpVoice"]),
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
                // Folder knowledge search (docs/design/folder-knowledge.md).
                .define("SQLITE_ENABLE_FTS5"),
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
        .target(name: "OpInferenceRemote", dependencies: ["OpCore", "OpInference", "OpNetwork"]),
        .target(name: "OpWeb", dependencies: ["OpCore", "OpSafety", "OpJournal", "OpNetwork"]),
        .target(name: "OpCompute"),
        .target(name: "OpVoice", dependencies: ["OpCore"]),
        // Bundled PDF engine: qpdf with its dependencies zlib and libjpeg-turbo, built from
        // unmodified upstream sources (see third_party/components.json); only the config headers
        // CMake would generate are written by hand. Same code on macOS, Linux and Windows.
        .target(
            name: "CZlibVendored",
            exclude: ["LICENSE"]
        ),
        // Folder knowledge's raw-deflate helper for Office files (our code, on the vendored zlib).
        .target(name: "CKnowledgeInflate", dependencies: ["CZlibVendored"]),
        .target(
            name: "CJPEGVendored",
            exclude: ["LICENSE.md", "README.ijg"],
            sources: [
                "src/jcapimin.c", "src/wrapper/jcapistd-8.c", "src/wrapper/jcapistd-12.c",
                "src/wrapper/jcapistd-16.c", "src/wrapper/jccoefct-8.c", "src/wrapper/jccoefct-12.c",
                "src/wrapper/jccolor-8.c", "src/wrapper/jccolor-12.c", "src/wrapper/jccolor-16.c",
                "src/wrapper/jcdctmgr-8.c", "src/wrapper/jcdctmgr-12.c", "src/wrapper/jcdiffct-8.c",
                "src/wrapper/jcdiffct-12.c", "src/wrapper/jcdiffct-16.c", "src/jchuff.c", "src/jcicc.c",
                "src/jcinit.c", "src/jclhuff.c", "src/wrapper/jclossls-8.c", "src/wrapper/jclossls-12.c",
                "src/wrapper/jclossls-16.c", "src/wrapper/jcmainct-8.c", "src/wrapper/jcmainct-12.c",
                "src/wrapper/jcmainct-16.c", "src/jcmarker.c", "src/jcmaster.c", "src/jcomapi.c", "src/jcparam.c",
                "src/jcphuff.c", "src/wrapper/jcprepct-8.c", "src/wrapper/jcprepct-12.c",
                "src/wrapper/jcprepct-16.c", "src/wrapper/jcsample-8.c", "src/wrapper/jcsample-12.c",
                "src/wrapper/jcsample-16.c", "src/jctrans.c", "src/jdapimin.c", "src/wrapper/jdapistd-8.c",
                "src/wrapper/jdapistd-12.c", "src/wrapper/jdapistd-16.c", "src/jdatadst.c", "src/jdatasrc.c",
                "src/wrapper/jdcoefct-8.c", "src/wrapper/jdcoefct-12.c", "src/wrapper/jdcolor-8.c",
                "src/wrapper/jdcolor-12.c", "src/wrapper/jdcolor-16.c", "src/wrapper/jddctmgr-8.c",
                "src/wrapper/jddctmgr-12.c", "src/wrapper/jddiffct-8.c", "src/wrapper/jddiffct-12.c",
                "src/wrapper/jddiffct-16.c", "src/jdhuff.c", "src/jdicc.c", "src/jdinput.c", "src/jdlhuff.c",
                "src/wrapper/jdlossls-8.c", "src/wrapper/jdlossls-12.c", "src/wrapper/jdlossls-16.c",
                "src/wrapper/jdmainct-8.c", "src/wrapper/jdmainct-12.c", "src/wrapper/jdmainct-16.c",
                "src/jdmarker.c", "src/jdmaster.c", "src/wrapper/jdmerge-8.c", "src/wrapper/jdmerge-12.c",
                "src/jdphuff.c", "src/wrapper/jdpostct-8.c", "src/wrapper/jdpostct-12.c",
                "src/wrapper/jdpostct-16.c", "src/wrapper/jdsample-8.c", "src/wrapper/jdsample-12.c",
                "src/wrapper/jdsample-16.c", "src/jdtrans.c", "src/jerror.c", "src/jfdctflt.c",
                "src/wrapper/jfdctfst-8.c", "src/wrapper/jfdctfst-12.c", "src/wrapper/jfdctint-8.c",
                "src/wrapper/jfdctint-12.c", "src/wrapper/jidctflt-8.c", "src/wrapper/jidctflt-12.c",
                "src/wrapper/jidctfst-8.c", "src/wrapper/jidctfst-12.c", "src/wrapper/jidctint-8.c",
                "src/wrapper/jidctint-12.c", "src/wrapper/jidctred-8.c", "src/wrapper/jidctred-12.c",
                "src/jmemmgr.c", "src/jmemnobs.c", "src/jpeg_nbits.c", "src/wrapper/jquant1-8.c",
                "src/wrapper/jquant1-12.c", "src/wrapper/jquant2-8.c", "src/wrapper/jquant2-12.c",
                "src/wrapper/jutils-8.c", "src/wrapper/jutils-12.c", "src/wrapper/jutils-16.c", "src/jaricom.c",
                "src/jcarith.c", "src/jdarith.c",
            ],
            cSettings: [.headerSearchPath("src")]
        ),
        .target(
            name: "CQPDFVendored",
            dependencies: ["CZlibVendored", "CJPEGVendored"],
            exclude: ["LICENSE.txt", "NOTICE.md", "Artistic-2.0", "libqpdf/sph/md_helper.c"],
            cxxSettings: [
                .headerSearchPath("libqpdf"),
                .define("QPDF_DISABLE_QTC", to: "1"),
            ],
            linkerSettings: [
                .linkedLibrary("advapi32", .when(platforms: [.windows])),
            ]
        ),
        .target(name: "OpDocuments", dependencies: ["OpCore", "OpSafety", "OpJournal", "OpTools", "CQPDFVendored"]),
        // Folder knowledge: the full-text index of the user's chosen folders, in its own SQLite file.
        .target(
            name: "OpKnowledge",
            dependencies: [
                "OpCore",
                "OpJournal",
                "OpSafety",
                "OpTools",
                "OpDocuments",
                "CKnowledgeInflate",
                .target(name: "CSQLite3", condition: .when(platforms: systemSQLitePlatforms)),
                .target(name: "CSQLiteVendored", condition: .when(platforms: vendoredSQLitePlatforms)),
            ]
        ),
        .target(name: "OpAgent", dependencies: ["OpCore", "OpSafety", "OpSkills", "OpInference", "OpCompute", "OpJournal"]),
        .target(
            name: "OpEvalKit",
            dependencies: ["OpCore", "OpSafety", "OpSkills", "OpInference", "OpCompute", "OpAgent"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(name: "OpRecovery", dependencies: ["OpCore", "OpSafety", "OpJournal", "OpStorage", "OpAgent"]),
        .target(name: "OpEvalExec", dependencies: ["OpEvalKit", "OpDocuments", "OpTools", "OpSafety", "OpJournal", "OpCore"]),
        .target(name: "OpKnowledgeEval", dependencies: ["OpKnowledge", "OpAgent", "OpEvalKit", "OpDocuments", "OpTools", "OpSafety",
                                                        "OpJournal", "OpInference", "OpCompute", "OpCore"]),
        .testTarget(name: "OpEvalKitTests", dependencies: ["OpEvalKit"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "OpAgentTests", dependencies: ["OpAgent", "OpTools", "OpSafety", "OpJournal", "OpCore", "OpSkills"]),
        .testTarget(name: "OpKnowledgeEvalTests", dependencies: ["OpKnowledgeEval", "OpKnowledge", "OpAgent", "OpInference", "OpCore"]),
        .testTarget(name: "OpEvalExecTests", dependencies: ["OpEvalExec", "OpEvalKit", "OpCore"]),
        .testTarget(name: "OpCoreTests", dependencies: ["OpCore"]),
        .testTarget(name: "OpSafetyTests", dependencies: ["OpSafety", "OpJournal", "OpCore"]),
        .testTarget(name: "OpJournalTests", dependencies: ["OpJournal", "OpCore"]),
        .testTarget(name: "OpRecoveryTests", dependencies: ["OpRecovery", "OpStorage", "OpSafety", "OpJournal", "OpCore", "OpTools"]),
        .testTarget(name: "OpToolsTests", dependencies: ["OpTools", "OpDocuments", "OpSafety", "OpJournal", "OpCore"]),
        .testTarget(name: "OpSkillsTests", dependencies: ["OpSkills"]),
        .testTarget(name: "OpStorageTests", dependencies: ["OpStorage", "OpCore"]),
        .testTarget(name: "OpInferenceTests", dependencies: ["OpInference"]),
        .testTarget(name: "OpNetworkTests", dependencies: ["OpNetwork", "OpCore"]),
        .testTarget(name: "OpInferenceRemoteTests",
                    dependencies: ["OpInferenceRemote", "OpInference", "OpNetwork", "OpCore", "OpAgent", "OpTools", "OpSafety",
                                   "OpJournal", "OpCompute"]),
        .testTarget(name: "OpWebTests", dependencies: ["OpWeb", "OpSafety", "OpNetwork", "OpCore"]),
        .testTarget(name: "OpComputeTests", dependencies: ["OpCompute"]),
        .testTarget(name: "OpKnowledgeTests", dependencies: ["OpKnowledge", "OpDocuments", "OpTools", "OpSafety", "OpJournal", "OpCore"]),
        .testTarget(name: "OpVoiceTests", dependencies: ["OpVoice", "OpCore"]),
        .testTarget(name: "OpDocumentsTests", dependencies: ["OpDocuments", "OpTools", "OpSafety", "OpJournal", "OpCore"]),
    ],
    cxxLanguageStandard: .cxx20
)
