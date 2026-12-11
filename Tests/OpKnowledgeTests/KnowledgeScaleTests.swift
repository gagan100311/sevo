import Foundation
import XCTest
@testable import OpKnowledge

/// The design's 10,000-file timing (step 8). Skipped unless OP_KNOWLEDGE_SCALE is set, because
/// it writes 10 copies of the 1,000-file fixture: OP_KNOWLEDGE_SCALE=10 swift test --filter KnowledgeScaleTests
final class KnowledgeScaleTests: XCTestCase {
    func testIndexTimingAtScale() throws {
        guard let copies = ProcessInfo.processInfo.environment["OP_KNOWLEDGE_SCALE"].flatMap(Int.init), copies > 0 else {
            throw XCTSkip("set OP_KNOWLEDGE_SCALE=10 for the 10,000-file timing")
        }
        let dir = try TempDir()
        let root = dir.path + "/scale"
        for n in 1...copies { _ = try KnowledgeFixture.write(to: root + "/copy\(n)") }
        let index = try KnowledgeIndex(path: dir.path + "/knowledge.sqlite")
        let service = KnowledgeService(index: index, scanner: FolderScanner(rules: ScanRules(excludedRoots: []), isPlaceholder: { _ in false }))
        try service.addFolder(root)
        let t0 = Date()
        let report = try XCTUnwrap(service.scan()[KnowledgePaths.normalize(root)])
        let indexSeconds = Date().timeIntervalSince(t0)
        let t1 = Date()
        let again = try XCTUnwrap(service.scan()[KnowledgePaths.normalize(root)])
        let rescanSeconds = Date().timeIntervalSince(t1)
        var timings: [Double] = []
        for query in ["monthly rent lease", "warranty water heater", "invoice total", "passport number", "Beacon handover",
                      "quarterly revenue", "insurance renewal", "meeting notes", "tax receipt", "flight booking"] {
            let s = Date()
            _ = try index.search(query)
            timings.append(Date().timeIntervalSince(s) * 1000)
        }
        timings.sort()
        let line = "knowledge scale: \(report.added) files indexed in \(String(format: "%.1f", indexSeconds)) s, "
            + "rescan (no changes) \(String(format: "%.1f", rescanSeconds)) s, search p50 \(String(format: "%.1f", timings[timings.count / 2])) ms, "
            + "max \(String(format: "%.1f", timings.last!)) ms, index \(try index.sizeOnDisk() / 1_048_576) MiB"
        print(line)
        XCTAssertEqual(report.added, copies * KnowledgeFixture.fileCount)
        XCTAssertEqual(again.unchanged, copies * KnowledgeFixture.fileCount)
    }
}
