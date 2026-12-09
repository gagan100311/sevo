import Foundation
import XCTest
@testable import OpWinBridge

final class ModelHostTests: XCTestCase {
    var data = ""
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    override func setUpWithError() throws {
        data = FileManager.default.temporaryDirectory.appendingPathComponent("opwin-models-\(UUID().uuidString)").path
        _ = Bridge.open(directory: data)
        let reply = try parse(Bridge.configure(json: #"{"catalogue":"\#(repo.path)/catalogue/models.v0.json"}"#))
        XCTAssertEqual(reply["ok"] as? Bool, true, "\(reply)")
    }

    override func tearDown() {
        ModelHost.shared.catalogue = nil
        ModelHost.shared.unload()
        try? FileManager.default.removeItem(atPath: data)
    }

    private func parse(_ json: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    func testOnlyLlamaModelsAndTheQwenGGUFIsTheDefault() throws {
        let list = try parse(Bridge.models())
        let models = try XCTUnwrap(list["models"] as? [[String: Any]])
        XCTAssertEqual(models.map { $0["id"] as? String }, ["qwen3.5-4b-q4km", "smollm3-3b-q4km"])
        XCTAssertEqual(models.first?["isDefault"] as? Bool, true)
        XCTAssertEqual(models.first?["installed"] as? Bool, false)
        XCTAssertNil(list["active"] as? String)
        XCTAssertEqual(models.first?["licence"] as? String, "Apache-2.0")
    }

    func testInstalledModelIsActiveAndDefaultWins() throws {
        func install(_ id: String, _ file: String) throws {
            let dir = data + "/Models/" + id
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try Data().write(to: URL(fileURLWithPath: dir + "/" + file))
        }
        try install("smollm3-3b-q4km", "SmolLM3-3B-Q4_K_M.gguf")
        let smol = ModelHost.shared.catalogue?.models.first { $0.id == "smollm3-3b-q4km" }
        let smolFile = try XCTUnwrap(smol?.files.first?.path)
        if smolFile != "SmolLM3-3B-Q4_K_M.gguf" { try install("smollm3-3b-q4km", smolFile) }
        XCTAssertEqual(try parse(Bridge.models())["active"] as? String, "smollm3-3b-q4km")
        try install("qwen3.5-4b-q4km", "Qwen3.5-4B-Q4_K_M.gguf")
        XCTAssertEqual(try parse(Bridge.models())["active"] as? String, "qwen3.5-4b-q4km")
    }

    func testWithoutARuntimeTheCheckSaysSo() throws {
        let reply = try parse(Bridge.runtimeCheck())
        let runtime = try XCTUnwrap(reply["runtime"] as? [String: Any])
        #if os(Windows)
        XCTAssertEqual(runtime["ok"] as? Bool, true, "\(runtime)")
        #else
        XCTAssertEqual(runtime["ok"] as? Bool, false)
        #endif
    }

    func testNoInstalledModelMeansNoProvider() throws {
        XCTAssertNil(try ModelHost.shared.provider(data: URL(fileURLWithPath: data)))
    }
}
