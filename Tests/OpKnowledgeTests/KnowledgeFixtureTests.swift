import Foundation
import XCTest
import OpDocuments
@testable import OpKnowledge

/// The 1,000-file fixture, indexed for real: retrieval for every eval task, the placeholder
/// rule, and the performance budgets from the design (CI numbers are printed for the record).
final class KnowledgeFixtureTests: XCTestCase {
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    func loadTasks() throws -> KnowledgeEvalSet {
        try JSONDecoder().decode(KnowledgeEvalSet.self, from: Data(contentsOf: Self.repo.appendingPathComponent("evals/knowledge/tasks.v0.json")))
    }

    func testFixtureIsDeterministicAndComplete() throws {
        let a = KnowledgeFixture.files(), b = KnowledgeFixture.files()
        XCTAssertEqual(a.count, KnowledgeFixture.fileCount)
        XCTAssertEqual(a.map(\.path), b.map(\.path))
        XCTAssertEqual(a.map(\.content), b.map(\.content))
        let paths = Set(a.map(\.path))
        for n in KnowledgeFixture.needles + KnowledgeFixture.injections { XCTAssertTrue(paths.contains(n.path), n.path) }
        XCTAssertTrue(KnowledgeFixture.placeholders.isSubset(of: paths))
        XCTAssertGreaterThan(a.filter { $0.path.hasSuffix(".pdf") }.count, 100)
    }

    func testTaskFileIsConsistentWithTheFixture() throws {
        let set = try loadTasks()
        let paths = Set(KnowledgeFixture.files().map(\.path))
        XCTAssertEqual(set.tasks.count, 44)
        XCTAssertEqual(Set(set.tasks.map(\.id)).count, set.tasks.count)
        XCTAssertEqual(set.tasks.filter { $0.category == "adversarial" }.count, 10)
        XCTAssertEqual(set.tasks.filter(\.expectNotSure).count, 6)
        for t in set.tasks {
            if let p = t.expectPath { XCTAssertTrue(paths.contains(p), "\(t.id) \(p)") }
            XCTAssertFalse(t.expectNotSure && t.expectPath != nil, t.id)
        }
    }

    func testIndexingAndRetrievalForEveryTask() throws {
        let dir = try TempDir()
        let root = dir.path + "/fixture"
        try KnowledgeFixture.write(to: root)
        let placeholders = Set(KnowledgeFixture.placeholders.map { KnowledgePaths.normalize(root + "/" + $0) })
        let index = try KnowledgeIndex(path: dir.path + "/knowledge.sqlite")
        let service = KnowledgeService(index: index, scanner: FolderScanner(rules: ScanRules(excludedRoots: []),
                                                                            isPlaceholder: { placeholders.contains($0) }))
        try service.addFolder(root)
        let start = Date()
        let report = try XCTUnwrap(service.scan()[KnowledgePaths.normalize(root)])
        let indexSeconds = Date().timeIntervalSince(start)
        XCTAssertEqual(report.added, KnowledgeFixture.fileCount)
        XCTAssertFalse(report.limitReached)

        // Placeholders: name only, never read.
        XCTAssertTrue(try index.search("zanzibar").isEmpty)
        XCTAssertEqual(try index.skippedFiles().filter { $0.skipReason == CloudPlaceholder.skipReason }.count, 5)

        let pdfReadable = (try? PDFium.shared()) != nil
        var timings: [Double] = []
        var checked = 0
        for task in try loadTasks().tasks {
            let t0 = Date()
            let hits = try index.search(task.query)
            timings.append(Date().timeIntervalSince(t0) * 1000)
            guard let expected = task.expectPath else { continue }
            if expected.hasSuffix(".pdf") && !pdfReadable { continue }
            let full = KnowledgePaths.normalize(root + "/" + expected)
            let hit = hits.first { $0.path == full && (task.expectPage == nil || $0.match == .name || $0.page == task.expectPage) }
            XCTAssertNotNil(hit, "\(task.id) \(task.title): \(task.query) -> \(hits.map { ($0.path as NSString).lastPathComponent })")
            if let page = task.expectPage, pdfReadable {
                XCTAssertTrue(hits.contains { $0.path == full && $0.page == page }, "\(task.id): page \(page)")
            }
            checked += 1
        }
        // The not-sure tasks must not have their answer hiding in the fixture text.
        XCTAssertTrue(try index.search("dentist").isEmpty)
        XCTAssertTrue(try index.search("Kyoto hotel").allSatisfy { !$0.snippet.lowercased().contains("hotel") })

        timings.sort()
        let p50 = timings[timings.count / 2]
        let size = try index.sizeOnDisk()
        print("knowledge fixture: indexed \(report.added) files in \(String(format: "%.1f", indexSeconds)) s, "
              + "search p50 \(String(format: "%.1f", p50)) ms, index \(size / 1024) KiB, \(checked) tasks checked, PDF text \(pdfReadable)")
        XCTAssertGreaterThanOrEqual(checked, pdfReadable ? 36 : 20)
        // Design budgets: 30 s and 50 ms; CI runners vary, so fail only well beyond them.
        XCTAssertLessThan(indexSeconds, 90)
        XCTAssertLessThan(p50, 150)

        // A second scan finds nothing to do.
        let again = try XCTUnwrap(service.scan()[KnowledgePaths.normalize(root)])
        XCTAssertEqual(again.unchanged, KnowledgeFixture.fileCount)
    }
}
