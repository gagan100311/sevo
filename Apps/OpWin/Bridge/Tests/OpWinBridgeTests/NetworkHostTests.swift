import Foundation
import XCTest
import OpCore
@testable import OpWinBridge

final class NetworkHostTests: XCTestCase {
    var data = ""
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    override func setUpWithError() throws {
        data = FileManager.default.temporaryDirectory.appendingPathComponent("opwin-net-\(UUID().uuidString)").path
        XCTAssertEqual(try parse(Bridge.open(directory: data))["ok"] as? Bool, true)
        _ = Bridge.configure(json: #"{"catalogue":"\#(repo.path)/catalogue/models.v0.json"}"#)
    }

    override func tearDown() {
        ModelHost.shared.catalogue = nil
        try? FileManager.default.removeItem(atPath: data)
    }

    private func parse(_ json: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    func testOfflineIsSavedAndSurvivesReopen() throws {
        XCTAssertEqual(try parse(Bridge.networkState())["offline"] as? Bool, false)
        XCTAssertEqual(try parse(Bridge.setOffline(true))["ok"] as? Bool, true)
        XCTAssertEqual(try parse(Bridge.networkState())["offline"] as? Bool, true)
        _ = Bridge.open(directory: data)
        XCTAssertEqual(try parse(Bridge.networkState())["offline"] as? Bool, true)
        _ = Bridge.setOffline(false)
    }

    func testDownloadNeedsTheLicenceAndRespectsOffline() throws {
        let refused = try parse(Bridge.modelDownload(id: "qwen3.5-4b-q4km", licenceAccepted: false))
        XCTAssertEqual(refused["ok"] as? Bool, false)
        XCTAssertTrue((refused["error"] as? String)?.contains("licence") == true, "\(refused)")

        _ = Bridge.setOffline(true)
        let offline = try parse(Bridge.modelDownload(id: "qwen3.5-4b-q4km", licenceAccepted: true))
        XCTAssertEqual(offline["ok"] as? Bool, false)
        XCTAssertTrue((offline["error"] as? String)?.contains("Offline") == true, "\(offline)")
        _ = Bridge.setOffline(false)

        // MLX entries are not Windows models.
        XCTAssertEqual(try parse(Bridge.modelDownload(id: "qwen3.5-4b-mlx-4bit", licenceAccepted: true))["ok"] as? Bool, false)
    }

    func testLogReadsTheStoreWithFilterAndISODates() throws {
        try NetworkHost.shared.record(NetworkLogEntry(timestamp: Date(timeIntervalSince1970: 1_800_000_000), initiator: "updater",
                                                      purpose: "Check for updates", method: "GET", host: "example.org", path: "/appcast.xml",
                                                      bytesSent: 0, bytesReceived: 10, payloadSummary: "", outcome: .blocked, detail: "offline"))
        let all = try XCTUnwrap(try parse(Bridge.networkLog(limit: 10, filter: "all"))["entries"] as? [[String: Any]])
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all.first?["timestamp"] as? String, "2027-01-15T08:00:00Z")
        XCTAssertEqual((try parse(Bridge.networkLog(limit: 10, filter: "blocked"))["entries"] as? [Any])?.count, 1)
        XCTAssertEqual((try parse(Bridge.networkLog(limit: 10, filter: "failed"))["entries"] as? [Any])?.count, 0)
    }
}
