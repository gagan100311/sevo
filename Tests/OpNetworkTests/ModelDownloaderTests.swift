import Foundation
import XCTest
import OpCore
@testable import OpNetwork

/// A fake Hugging Face: serves files by URL, honours Range (or not), can redirect to a CDN,
/// and can cut a transfer short once.
final class FakeHub: NetworkTransport, @unchecked Sendable {
    private let lock = NSLock()
    let files: [String: Data]
    var honoursRange = true
    var redirectToCDN = false
    var cutAfterBytes: Int?
    private var _requests: [NetworkRequest] = []
    var requests: [NetworkRequest] { locked { _requests } }
    func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    init(files: [String: Data]) { self.files = files }

    struct Cut: Error {}

    func send(_ request: NetworkRequest) async throws -> NetworkResponse {
        NetworkResponse(status: 405)
    }

    func download(_ request: NetworkRequest, to file: URL, progress: @escaping @Sendable (Int64) -> Void) async throws -> NetworkResponse {
        locked { _requests.append(request) }
        var key = request.url.absoluteString
        if redirectToCDN, request.url.host == "huggingface.co" {
            return NetworkResponse(status: 302, headers: ["Location": "https://cas-bridge.xethub.hf.co/x?file=" + request.url.path])
        }
        if request.url.host == "cas-bridge.xethub.hf.co" {
            let path = URLComponents(url: request.url, resolvingAgainstBaseURL: false)!.queryItems!.first!.value!
            key = "https://huggingface.co" + path
        }
        guard let data = files[key] else { return NetworkResponse(status: 404) }
        var start = 0
        var status = 200
        if honoursRange, let range = request.range, range.hasPrefix("bytes="), let n = Int(range.dropFirst(6).dropLast()) {
            start = n; status = 206
        }
        var chunk = data.subdata(in: start..<data.count)
        // Cut the first transfer that is longer than the limit, once.
        let available = chunk.count
        let cut: Int? = locked {
            guard let limit = cutAfterBytes, available > limit else { return nil }
            cutAfterBytes = nil
            return limit
        }
        if let cut { chunk = chunk.prefix(cut) }
        if status == 200 || !FileManager.default.fileExists(atPath: file.path) {
            try chunk.write(to: file)
        } else {
            let h = try FileHandle(forWritingTo: file)
            try h.seekToEnd(); try h.write(contentsOf: chunk); try h.close()
        }
        progress(Int64(chunk.count))
        if cut != nil { throw Cut() }
        return NetworkResponse(status: status)
    }
}

final class ModelDownloaderTests: XCTestCase {
    let weights = Data((0..<10_000).map { UInt8(truncatingIfNeeded: $0 * 7) })
    let config = Data(#"{"model_type":"qwen3"}"#.utf8)
    var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("op-dl-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    var model: ModelCatalogue.Model {
        ModelCatalogue.Model(id: "qwen-test", name: "Qwen test", runtime: "mlx", licence: "Apache-2.0",
                             licenceURL: "https://www.apache.org/licenses/LICENSE-2.0", repo: "org/qwen-test",
                             revision: "abc123", isDefault: true,
                             files: [ModelCatalogue.File(path: "config.json", size: Int64(config.count), sha256: SHA256.hex(config)),
                                     ModelCatalogue.File(path: "model.safetensors", size: Int64(weights.count), sha256: SHA256.hex(weights))])
    }

    func hub() -> FakeHub {
        FakeHub(files: ["https://huggingface.co/org/qwen-test/resolve/abc123/config.json": config,
                        "https://huggingface.co/org/qwen-test/resolve/abc123/model.safetensors": weights])
    }

    func gate(_ transport: NetworkTransport, offline: Bool = false) -> (NetworkGate, MemoryNetworkLog) {
        let log = MemoryNetworkLog()
        let policy = NetworkPolicy(offline: offline, modelDownloadDomains: ModelCatalogue.downloadDomains)
        return (NetworkGate(policy: policy, transport: transport, log: log), log)
    }

    func testDownloadsVerifiesAndLogsEachFile() async throws {
        let h = hub()
        let (g, log) = gate(h)
        let dir = try await ModelDownloader(gate: g).download(model, into: root, licenceAccepted: true)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("model.safetensors")), weights)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("config.json")), config)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("model.safetensors.part").path))
        let entries = await log.entries
        XCTAssertEqual(entries.count, 2)
        XCTAssertTrue(entries.allSatisfy { $0.outcome == .completed && $0.initiator == "modelDownload" })
        XCTAssertEqual(entries[1].bytesReceived, weights.count)
        XCTAssertEqual(entries[1].purpose, "Download Qwen test (file 2 of 2)")
    }

    func testProgressReportsVerifyingThenVerifiedPerFile() async throws {
        final class Phases: @unchecked Sendable {
            let lock = NSLock(); var list: [String] = []
            func add(_ s: String) { lock.lock(); list.append(s); lock.unlock() }
        }
        let phases = Phases()
        let (g, _) = gate(hub())
        _ = try await ModelDownloader(gate: g).download(model, into: root, licenceAccepted: true) { p in
            if p.phase != .downloading { phases.add("\(p.fileIndex) \(p.phase.rawValue)") }
        }
        XCTAssertEqual(phases.list, ["1 verifying", "1 verified", "2 verifying", "2 verified"])
        XCTAssertTrue(ModelCatalogue.isInstalled(model, in: root))
        // A second run checks the files in place and downloads nothing.
        let again = Phases()
        let (g2, log2) = gate(hub())
        _ = try await ModelDownloader(gate: g2).download(model, into: root, licenceAccepted: true) { p in again.add("\(p.fileIndex) \(p.phase.rawValue)") }
        XCTAssertEqual(again.list, ["1 verifying", "1 verified", "2 verifying", "2 verified"])
        let entries = await log2.entries
        XCTAssertTrue(entries.isEmpty)
    }

    func testInstalledNeedsEveryFile() throws {
        XCTAssertFalse(ModelCatalogue.isInstalled(model, in: root))
        let dir = root.appendingPathComponent(model.id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try config.write(to: dir.appendingPathComponent("config.json"))
        XCTAssertFalse(ModelCatalogue.isInstalled(model, in: root))
        try weights.write(to: dir.appendingPathComponent("model.safetensors.part"))
        XCTAssertFalse(ModelCatalogue.isInstalled(model, in: root))  // a partial file does not count
    }

    func testLicenceMustBeAccepted() async {
        let (g, log) = gate(hub())
        do {
            _ = try await ModelDownloader(gate: g).download(model, into: root, licenceAccepted: false)
            XCTFail("expected an error")
        } catch let e as DownloadError {
            XCTAssertEqual(e, .licenceNotAccepted(model: "Qwen test"))
        } catch { XCTFail("\(error)") }
        let count = await log.entries.count
        XCTAssertEqual(count, 0)
    }

    func testOfflineBlocksAndLogs() async {
        let (g, log) = gate(hub(), offline: true)
        do {
            _ = try await ModelDownloader(gate: g).download(model, into: root, licenceAccepted: true)
            XCTFail("expected a block")
        } catch let b as NetworkBlocked {
            XCTAssertEqual(b.reason, .offline)
        } catch { XCTFail("\(error)") }
        let outcomes = await log.entries.map(\.outcome)
        XCTAssertEqual(outcomes, [.blocked])
    }

    func testResumesAfterACutWithRange() async throws {
        let h = hub()
        let (g, _) = gate(h)
        let d = ModelDownloader(gate: g)
        h.cutAfterBytes = 4000
        do {
            _ = try await d.download(model, into: root, licenceAccepted: true)
        } catch {}
        // config.json is shorter than the limit and completes; the weights are cut at 4000 bytes.
        let dir = try await d.download(model, into: root, licenceAccepted: true)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("model.safetensors")), weights)
        XCTAssertTrue(h.requests.contains { $0.range != nil })
    }

    func testServerIgnoringRangeStillProducesACorrectFile() async throws {
        let h = hub()
        h.honoursRange = false
        let (g, _) = gate(h)
        let dir0 = root.appendingPathComponent("qwen-test")
        try FileManager.default.createDirectory(at: dir0, withIntermediateDirectories: true)
        try weights.prefix(3000).write(to: dir0.appendingPathComponent("model.safetensors.part"))
        let dir = try await ModelDownloader(gate: g).download(model, into: root, licenceAccepted: true)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("model.safetensors")), weights)
    }

    func testCorruptFileIsDeletedAndReported() async throws {
        var bad = model
        bad.files[1].sha256 = String(repeating: "0", count: 64)
        let (g, _) = gate(hub())
        do {
            _ = try await ModelDownloader(gate: g).download(bad, into: root, licenceAccepted: true)
            XCTFail("expected a hash mismatch")
        } catch let e as DownloadError {
            XCTAssertEqual(e, .hashMismatch(file: "model.safetensors"))
        }
        let part = root.appendingPathComponent("qwen-test/model.safetensors.part")
        XCTAssertFalse(FileManager.default.fileExists(atPath: part.path))
    }

    func testVerifiedFilesAreNotDownloadedAgain() async throws {
        let h = hub()
        let (g, _) = gate(h)
        let d = ModelDownloader(gate: g)
        _ = try await d.download(model, into: root, licenceAccepted: true)
        _ = try await d.download(model, into: root, licenceAccepted: true)
        XCTAssertEqual(h.requests.count, 2)
    }

    func testRedirectToCDNFollowedThroughThePolicy() async throws {
        let h = hub()
        h.redirectToCDN = true
        let (g, log) = gate(h)
        _ = try await ModelDownloader(gate: g).download(model, into: root, licenceAccepted: true)
        let hosts = await log.entries.map(\.host)
        XCTAssertEqual(hosts, ["huggingface.co", "cas-bridge.xethub.hf.co", "huggingface.co", "cas-bridge.xethub.hf.co"])
    }

    func testUnsafeCataloguePathsAreRefused() {
        XCTAssertFalse(ModelDownloader.isSafe("../evil"))
        XCTAssertFalse(ModelDownloader.isSafe("/etc/passwd"))
        XCTAssertFalse(ModelDownloader.isSafe("a//b"))
        XCTAssertFalse(ModelDownloader.isSafe("a\\b"))
        XCTAssertTrue(ModelDownloader.isSafe("tokenizer/vocab.json"))
    }
}

final class ModelCatalogueTests: XCTestCase {
    func testRepositoryCatalogueIsWellFormed() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("catalogue/models.v0.json")
        let catalogue = try ModelCatalogue.load(from: url)
        XCTAssertEqual(catalogue.models.filter { $0.isDefault == true }.map(\.id), ["qwen3.5-4b-mlx-4bit"])
        XCTAssertEqual(catalogue.defaultModel?.id, "qwen3.5-4b-mlx-4bit")
        XCTAssertEqual(Set(catalogue.models.map(\.id)).count, catalogue.models.count)
        for model in catalogue.models {
            XCTAssertTrue(["mlx", "llama.cpp"].contains(model.runtime), model.id)
            XCTAssertEqual(model.revision.count, 40, model.id)
            XCTAssertFalse(model.files.isEmpty, model.id)
            for file in model.files {
                XCTAssertTrue(ModelDownloader.isSafe(file.path), file.path)
                XCTAssertEqual(file.sha256.count, 64, file.path)
                XCTAssertTrue(file.sha256.allSatisfy { "0123456789abcdef".contains($0) }, file.path)
                XCTAssertGreaterThan(file.size, 0, file.path)
                let u = try XCTUnwrap(ModelCatalogue.url(model, file))
                let policy = NetworkPolicy(modelDownloadDomains: ModelCatalogue.downloadDomains)
                XCTAssertEqual(policy.evaluate(NetworkRequest(u, initiator: .modelDownload, purpose: "p")), .allow, u.absoluteString)
            }
        }
    }

    func testSpeechModelsAreKeptApartFromPlannerModels() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("catalogue/models.v0.json")
        let catalogue = try ModelCatalogue.load(from: url)
        let speech = try XCTUnwrap(catalogue.speechModels)
        XCTAssertEqual(catalogue.defaultSpeechModel?.id, "whisper-large-v3-turbo-q5_0")
        XCTAssertEqual(catalogue.voiceActivityModel?.id, "silero-vad-v5.1.2")
        XCTAssertTrue(catalogue.models.allSatisfy { $0.runtime != "whisper.cpp" }, "planner list holds no speech model")
        XCTAssertTrue(Set(speech.map(\.id)).isDisjoint(with: catalogue.models.map(\.id)))
        for model in speech {
            XCTAssertEqual(model.runtime, "whisper.cpp", model.id)
            XCTAssertTrue(["speechToText", "voiceActivity"].contains(model.role ?? ""), model.id)
            XCTAssertEqual(model.revision.count, 40, model.id)
            XCTAssertEqual(model.files.count, 1, model.id)
            for file in model.files {
                XCTAssertTrue(ModelDownloader.isSafe(file.path), file.path)
                XCTAssertEqual(file.sha256.count, 64, file.path)
                // PRD memory budget: speech-to-text at most 1 GB.
                XCTAssertLessThan(file.size, 1_000_000_000, file.path)
                let u = try XCTUnwrap(ModelCatalogue.url(model, file))
                let policy = NetworkPolicy(modelDownloadDomains: ModelCatalogue.downloadDomains)
                XCTAssertEqual(policy.evaluate(NetworkRequest(u, initiator: .modelDownload, purpose: "p")), .allow, u.absoluteString)
            }
        }
    }
}
