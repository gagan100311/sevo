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

    func testUpdaterCheckFollowsTheGatePolicyAndLogsRefusals() throws {
        let feed = "https://github.com/gagan100311/sevo/releases/download/updates/appcast-windows.xml"
        XCTAssertEqual(try parse(Bridge.updaterCheck(url: feed, purpose: ""))["allowed"] as? Bool, true)

        let elsewhere = try parse(Bridge.updaterCheck(url: "https://example.org/appcast.xml", purpose: ""))
        XCTAssertEqual(elsewhere["allowed"] as? Bool, false)
        XCTAssertEqual(elsewhere["reason"] as? String, "domainNotAllowed")
        XCTAssertEqual(try parse(Bridge.updaterCheck(url: "http://github.com/a.xml", purpose: ""))["reason"] as? String, "notHTTPS")

        _ = Bridge.setOffline(true)
        let offline = try parse(Bridge.updaterCheck(url: feed, purpose: "Check for updates"))
        XCTAssertEqual(offline["allowed"] as? Bool, false)
        XCTAssertEqual(offline["reason"] as? String, "offline")
        XCTAssertTrue((offline["text"] as? String)?.contains("Offline") == true)
        _ = Bridge.setOffline(false)

        let blocked = try XCTUnwrap(try parse(Bridge.networkLog(limit: 10, filter: "blocked"))["entries"] as? [[String: Any]])
        XCTAssertEqual(blocked.count, 3)
        XCTAssertTrue(blocked.allSatisfy { ($0["initiator"] as? String) == "updater" }, "\(blocked)")
        XCTAssertEqual(try parse(Bridge.updaterCheck(url: "not a url", purpose: ""))["ok"] as? Bool, false)
    }

    func testUpdaterLogRecordsWhatWinSparkleDid() throws {
        let json = #"{"purpose":"Check for updates","url":"https://github.com/gagan100311/sevo/releases/download/updates/appcast-windows.xml?x=1","outcome":"completed","detail":"No update","durationMs":420}"#
        XCTAssertEqual(try parse(Bridge.updaterLog(json: json))["ok"] as? Bool, true)
        let entry = try XCTUnwrap((try parse(Bridge.networkLog(limit: 1, filter: "all"))["entries"] as? [[String: Any]])?.first)
        XCTAssertEqual(entry["host"] as? String, "github.com")
        XCTAssertEqual(entry["outcome"] as? String, "completed")
        XCTAssertEqual(entry["detail"] as? String, "No update")
        XCTAssertFalse((entry["path"] as? String ?? "").contains("x=1"), "query is redacted: \(entry)")
        XCTAssertEqual(try parse(Bridge.updaterLog(json: #"{"purpose":"x","outcome":"maybe"}"#))["ok"] as? Bool, false)
    }

    func testUpdaterSettingsAreShellSettings() throws {
        XCTAssertEqual(try parse(Bridge.settingSet(key: "updaterAutoCheck", value: "false"))["ok"] as? Bool, true)
        XCTAssertEqual(try parse(Bridge.settingGet(key: "updaterAutoCheck"))["value"] as? String, "false")
        XCTAssertEqual(try parse(Bridge.settingSet(key: "networkOffline", value: "false"))["ok"] as? Bool, false)
    }
}
