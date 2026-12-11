import Foundation
import XCTest
import OpDocuments
@testable import OpKnowledge

final class KnowledgeQueryTests: XCTestCase {
    func testWordsAreLowercasedDedupedAndCapped() {
        XCTAssertEqual(KnowledgeQuery.words("Invoice  invoice, ACME-2026!"), ["invoice", "acme", "2026"])
        let many = (1...20).map { "w\($0)" }.joined(separator: " ")
        XCTAssertEqual(KnowledgeQuery.words(many).count, KnowledgeQuery.maxWords)
        XCTAssertNil(KnowledgeQuery.all("  ?! ** "))
    }

    func testFTSSyntaxIsQuotedNeverParsed() {
        XCTAssertEqual(KnowledgeQuery.all("NEAR(a b) OR \"x"), "\"near\" \"a\" \"b\" \"or\" \"x\"")
        XCTAssertEqual(KnowledgeQuery.any("tax rate"), "\"tax\" OR \"rate\"")
        XCTAssertEqual(KnowledgeQuery.names("an invoice of q3"), "\"invoice\"")
        XCTAssertNil(KnowledgeQuery.names("q3 of"))
    }
}

final class TextChunkerTests: XCTestCase {
    func testChunksEndOnLinesWithRanges() {
        let lines = (1...100).map { String(repeating: "x", count: 49) + "\($0 % 10)" }
        let chunks = TextChunker.chunks(lines.joined(separator: "\n"), target: 500)
        XCTAssertGreaterThan(chunks.count, 5)
        XCTAssertEqual(chunks.first?.lineStart, 1)
        XCTAssertEqual(chunks.last?.lineEnd, 100)
        for (a, b) in zip(chunks, chunks.dropFirst()) { XCTAssertEqual(a.lineEnd! + 1, b.lineStart) }
    }

    func testLongLineIsSplitAndBlankTextGivesNothing() {
        let chunks = TextChunker.chunks("short\n" + String(repeating: "y", count: 1_200) + "\nend", target: 500)
        XCTAssertTrue(chunks.allSatisfy { $0.text.count <= 500 })
        XCTAssertEqual(chunks.map(\.text).joined().filter { $0 == "y" }.count, 1_200)
        XCTAssertTrue(chunks.contains { $0.text.contains("end") && $0.lineEnd == 3 })
        XCTAssertTrue(TextChunker.chunks(" \n\n \t").isEmpty)
    }
}

final class KnowledgePathsTests: XCTestCase {
    func testNormalize() {
        XCTAssertEqual(KnowledgePaths.normalize("/a/./b//c/../d/"), "/a/b/d")
        XCTAssertEqual(KnowledgePaths.normalize("/../x"), "/x")
        XCTAssertEqual(KnowledgePaths.normalize("C:\\Users\\g\\..\\Docs"), "C:/Users/Docs")
        XCTAssertEqual(KnowledgePaths.normalize("C:\\"), "C:/")
        XCTAssertEqual(KnowledgePaths.normalize("C:/.."), "C:/")
        XCTAssertTrue(KnowledgePaths.isInside("C:/Users/x", "C:/"))
        XCTAssertTrue(KnowledgePaths.isInside("/a/b", "/a"))
        XCTAssertFalse(KnowledgePaths.isInside("/ab", "/a"))
        XCTAssertFalse(KnowledgePaths.isInside("/a", "/a"))
    }
}

final class KnowledgeIndexTests: XCTestCase {
    let fp = KnowledgeIndex.Fingerprint(size: 1, modified: 1, contentHash: nil)

    func makeIndex() throws -> (KnowledgeIndex, KnowledgeFolder) {
        let index = try KnowledgeIndex(path: ":memory:")
        return (index, try index.addFolder("/docs"))
    }

    func testOpensWithFullTextSearch() throws {
        let index = try KnowledgeIndex(path: ":memory:")
        XCTAssertEqual(try index.schemaVersionOnDisk(), KnowledgeIndex.schemaVersion)
        XCTAssertTrue(try index.folders().isEmpty)
    }

    func testContentHitCitesLinesAndRanksBestFirst() throws {
        let (index, folder) = try makeIndex()
        try index.store("/docs/notes.md", folderId: folder.id, fingerprint: fp, extraction: .chunks([
            KnowledgeChunk(text: "Meeting notes about the garden.", lineStart: 1, lineEnd: 40),
            KnowledgeChunk(text: "The renewal fee for the lease is 1,450 rupees. Lease lease lease.", lineStart: 41, lineEnd: 80),
        ]))
        try index.store("/docs/other.txt", folderId: folder.id, fingerprint: fp,
                        extraction: .chunks([KnowledgeChunk(text: "A lease is mentioned once here.", lineStart: 1, lineEnd: 3)]))
        let hits = try index.search("lease renewal fee")
        XCTAssertEqual(hits.first?.path, "/docs/notes.md")
        XCTAssertEqual(hits.first?.match, .content)
        XCTAssertEqual(hits.first?.lineStart, 41)
        XCTAssertEqual(hits.first?.lineEnd, 80)
        XCTAssertTrue(hits.first!.snippet.contains("1,450"), hits.first!.snippet)
        XCTAssertEqual(hits.first?.folder, "/docs")
    }

    func testFallsBackToAnyWordWhenAllWordsFindTooLittle() throws {
        let (index, folder) = try makeIndex()
        try index.store("/docs/a.txt", folderId: folder.id, fingerprint: fp, extraction: .chunks([KnowledgeChunk(text: "passport renewal")]))
        try index.store("/docs/b.txt", folderId: folder.id, fingerprint: fp, extraction: .chunks([KnowledgeChunk(text: "visa photo")]))
        let hits = try index.search("passport visa")
        XCTAssertEqual(Set(hits.map(\.path)), ["/docs/a.txt", "/docs/b.txt"])
    }

    func testNameMatchesBySubstringFirst() throws {
        let (index, folder) = try makeIndex()
        try index.store("/docs/Invoices-2026/ACME invoice March.pdf", folderId: folder.id, fingerprint: fp, extraction: .nameOnly(reason: nil))
        try index.store("/docs/letter.txt", folderId: folder.id, fingerprint: fp,
                        extraction: .chunks([KnowledgeChunk(text: "Please send the invoice.")]))
        let hits = try index.search("invo")
        XCTAssertEqual(hits.first?.path, "/docs/Invoices-2026/ACME invoice March.pdf")
        XCTAssertEqual(hits.first?.match, .name)
        XCTAssertEqual(try index.search("invoice").map(\.path).count, 2)
    }

    func testDiacriticsAndCaseAreIgnored() throws {
        let (index, folder) = try makeIndex()
        try index.store("/docs/menu.txt", folderId: folder.id, fingerprint: fp, extraction: .chunks([KnowledgeChunk(text: "Café Déjà Vu opens at 9")]))
        XCTAssertEqual(try index.search("cafe deja").first?.path, "/docs/menu.txt")
    }

    func testHostileQueriesDoNotThrow() throws {
        let (index, folder) = try makeIndex()
        try index.store("/docs/a.txt", folderId: folder.id, fingerprint: fp, extraction: .chunks([KnowledgeChunk(text: "near the end")]))
        for q in ["NEAR(", "\"", "a OR", "text:end", "^end*", "AND AND", "' OR 1=1 --", "", "日本語のテキスト", "e\u{0}nd"] {
            XCTAssertNoThrow(try index.search(q), q)
        }
        XCTAssertEqual(try index.search("NEAR").first?.path, "/docs/a.txt")
    }

    func testFolderFilterAndUnknownFolder() throws {
        let index = try KnowledgeIndex(path: ":memory:")
        let a = try index.addFolder("/a"), b = try index.addFolder("/b")
        try index.store("/a/x.txt", folderId: a.id, fingerprint: fp, extraction: .chunks([KnowledgeChunk(text: "budget")]))
        try index.store("/b/y.txt", folderId: b.id, fingerprint: fp, extraction: .chunks([KnowledgeChunk(text: "budget")]))
        XCTAssertEqual(try index.search("budget").count, 2)
        XCTAssertEqual(try index.search("budget", folder: "/b").map(\.path), ["/b/y.txt"])
        XCTAssertThrowsError(try index.search("budget", folder: "/c")) { XCTAssertEqual($0 as? KnowledgeError, .notIndexed("/c")) }
    }

    func testReplacingAndRemovingKeepFullTextInSync() throws {
        let (index, folder) = try makeIndex()
        try index.store("/docs/a.txt", folderId: folder.id, fingerprint: fp, extraction: .chunks([KnowledgeChunk(text: "old words")]))
        try index.store("/docs/a.txt", folderId: folder.id, fingerprint: fp, extraction: .chunks([KnowledgeChunk(text: "new words")]))
        XCTAssertTrue(try index.search("old").isEmpty)
        XCTAssertEqual(try index.search("new").count, 1)
        try index.removeFile("/docs/a.txt")
        XCTAssertTrue(try index.search("words").isEmpty)
        XCTAssertTrue(try index.search("a.txt").isEmpty)
    }

    func testRemovingAFolderDeletesItsIndexAtOnce() throws {
        let (index, folder) = try makeIndex()
        try index.store("/docs/secret.txt", folderId: folder.id, fingerprint: fp, extraction: .chunks([KnowledgeChunk(text: "salary figures")]))
        try index.removeFolder("/docs")
        XCTAssertTrue(try index.search("salary").isEmpty)
        XCTAssertTrue(try index.search("secret").isEmpty)
        XCTAssertEqual(try index.totalFileCount(), 0)
        XCTAssertThrowsError(try index.removeFolder("/docs"))
    }

    func testNestedFoldersAreNeverIndexedTwice() throws {
        let index = try KnowledgeIndex(path: ":memory:")
        let child = try index.addFolder("/home/me/Documents/Taxes")
        try index.store("/home/me/Documents/Taxes/2025.txt", folderId: child.id, fingerprint: fp, extraction: .chunks([KnowledgeChunk(text: "refund")]))
        XCTAssertThrowsError(try index.addFolder("/home/me/Documents/Taxes/2025")) {
            XCTAssertEqual($0 as? KnowledgeError, .alreadyCovered(folder: "/home/me/Documents/Taxes/2025", by: "/home/me/Documents/Taxes"))
        }
        let parent = try index.addFolder("/home/me/Documents")
        XCTAssertEqual(try index.folders().map(\.path), ["/home/me/Documents"])
        XCTAssertEqual(try index.file(at: "/home/me/Documents/Taxes/2025.txt")?.folderId, parent.id)
        XCTAssertEqual(try index.search("refund").first?.folder, "/home/me/Documents")
    }

    func testPauseAndSkippedList() throws {
        let (index, folder) = try makeIndex()
        try index.store("/docs/huge.log", folderId: folder.id, fingerprint: fp, extraction: .nameOnly(reason: "larger than 5 MB"))
        try index.store("/docs/photo.jpg", folderId: folder.id, fingerprint: fp, extraction: .nameOnly(reason: nil))
        try index.setState(.paused, for: "/docs")
        let f = try index.folders()[0]
        XCTAssertEqual(f.state, .paused)
        XCTAssertEqual(f.fileCount, 2)
        XCTAssertEqual(f.skippedCount, 1)
        XCTAssertEqual(try index.skippedFiles().map(\.path), ["/docs/huge.log"])
    }

    func testCrashDuringExtractionIsRecordedNotRetried() throws {
        let dir = try TempDir()
        let dbPath = dir.path + "/knowledge.sqlite"
        do {
            let index = try KnowledgeIndex(path: dbPath)
            let folder = try index.addFolder("/docs")
            try index.beginExtracting("/docs/bad.pdf", folderId: folder.id,
                                      fingerprint: .init(size: 10, modified: 5, contentHash: "abc"))
            // The app "crashes" here: store() never runs.
        }
        let reopened = try KnowledgeIndex(path: dbPath)
        XCTAssertEqual(try reopened.recoverInterrupted(), ["/docs/bad.pdf"])
        let file = try XCTUnwrap(reopened.file(at: "/docs/bad.pdf"))
        XCTAssertEqual(file.skipReason, KnowledgeIndex.crashedReason)
        XCTAssertEqual(file.size, 10)
        XCTAssertEqual(file.contentHash, "abc")
        XCTAssertEqual(try reopened.recoverInterrupted(), [])
    }

    func testChunkTextByPage() throws {
        let (index, folder) = try makeIndex()
        try index.store("/docs/r.pdf", folderId: folder.id, fingerprint: fp, extraction: .chunks([
            KnowledgeChunk(text: "page one", page: 1), KnowledgeChunk(text: "page two", page: 2),
        ]))
        XCTAssertEqual(try index.chunkText(path: "/docs/r.pdf", page: 2), "page two")
        XCTAssertNil(try index.chunkText(path: "/docs/r.pdf", page: 3))
    }
}

final class FolderScannerTests: XCTestCase {
    func service(_ dir: TempDir, extractors: ExtractorSet = ExtractorSet(), limit: Int = KnowledgeLimits.totalFiles) throws -> KnowledgeService {
        let index = try KnowledgeIndex(path: ":memory:")
        let rules = ScanRules.defaults(home: dir.path + "/home", appData: dir.path + "/home/appdata")
        return KnowledgeService(index: index, scanner: FolderScanner(rules: rules, extractors: extractors, totalFileLimit: limit))
    }

    func testScanAddsUpdatesAndRemoves() throws {
        let dir = try TempDir()
        try dir.write("docs/a.txt", "The boiler was serviced on 12 March.")
        try dir.write("docs/sub/b.md", "Plumber: Ravi, 98765")
        try dir.write("docs/photo.jpg", "not really a jpeg")
        let s = try service(dir)
        try s.addFolder(dir.path + "/docs")
        var report = try XCTUnwrap(s.scan().values.first)
        XCTAssertEqual(report.added, 3)
        XCTAssertEqual(try s.index.search("boiler serviced").first?.path, dir.path + "/docs/a.txt")
        XCTAssertEqual(try s.index.search("photo").first?.match, .name)

        report = try XCTUnwrap(s.scan().values.first)
        XCTAssertEqual(report.unchanged, 3)
        XCTAssertEqual(report.added + report.updated + report.removed, 0)

        // Same size, same time: only the content hash shows the change.
        let path = dir.path + "/docs/a.txt"
        let modified = try FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as! Date
        try dir.write("docs/a.txt", "The heater was serviced on 12 March.")
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: path)
        try FileManager.default.removeItem(atPath: dir.path + "/docs/sub/b.md")
        report = try XCTUnwrap(s.scan().values.first)
        XCTAssertEqual(report.updated, 1)
        XCTAssertEqual(report.removed, 1)
        XCTAssertTrue(try s.index.search("boiler").isEmpty)
        XCTAssertEqual(try s.index.search("heater").count, 1)
        XCTAssertTrue(try s.index.search("Ravi").isEmpty)
        XCTAssertNotNil(try s.index.folders().first?.lastScan)
    }

    func testSkipsHiddenLinksPackagesAndExcludedFolders() throws {
        let dir = try TempDir()
        try dir.write("home/docs/.hidden.txt", "zebra")
        try dir.write("home/docs/.git/config", "zebra")
        try dir.write("home/docs/node_modules/x/readme.md", "zebra")
        try dir.write("home/docs/Tool.app/Contents/info.txt", "zebra")
        try dir.write("home/docs/kept.txt", "zebra kept")
        try dir.write("home/outside/secret.txt", "zebra outside")
        try dir.write("home/appdata/cache.txt", "zebra appdata")
        try FileManager.default.createSymbolicLink(atPath: dir.path + "/home/docs/link.txt", withDestinationPath: dir.path + "/home/outside/secret.txt")
        try FileManager.default.createSymbolicLink(atPath: dir.path + "/home/docs/linkdir", withDestinationPath: dir.path + "/home/outside")
        let s = try service(dir)
        try s.addFolder(dir.path + "/home")
        try s.scan()
        let paths = Set(try s.index.search("zebra", limit: 50).map(\.path))
        XCTAssertEqual(paths, [dir.path + "/home/docs/kept.txt", dir.path + "/home/outside/secret.txt"])
    }

    func testRefusesSystemFoldersAndFiles() throws {
        let dir = try TempDir()
        try dir.write("home/Library/Mail/x.txt", "mail")
        try dir.write("home/file.txt", "x")
        let s = try service(dir)
        XCTAssertThrowsError(try s.addFolder(dir.path + "/home/Library")) { XCTAssertEqual($0 as? KnowledgeError, .excluded(dir.path + "/home/Library")) }
        XCTAssertThrowsError(try s.addFolder(dir.path + "/home/Library/Mail"))
        XCTAssertThrowsError(try s.addFolder(dir.path + "/home/appdata"))
        XCTAssertThrowsError(try s.addFolder(dir.path + "/home/file.txt")) { XCTAssertEqual($0 as? KnowledgeError, .notAFolder(dir.path + "/home/file.txt")) }
        XCTAssertThrowsError(try s.addFolder(dir.path + "/nowhere"))
    }

    func testMissingFolderKeepsItsIndex() throws {
        let dir = try TempDir()
        try dir.write("drive/a.txt", "archive")
        let s = try service(dir)
        try s.addFolder(dir.path + "/drive")
        try s.scan()
        try FileManager.default.moveItem(atPath: dir.path + "/drive", toPath: dir.path + "/unplugged")
        let report = try XCTUnwrap(s.scan().values.first)
        XCTAssertTrue(report.interrupted)
        XCTAssertEqual(try s.index.search("archive").count, 1)
    }

    func testStoppedScanRemovesNothing() throws {
        let dir = try TempDir()
        try dir.write("d/a.txt", "one")
        try dir.write("d/b.txt", "two")
        let s = try service(dir)
        try s.addFolder(dir.path + "/d")
        try s.scan()
        try FileManager.default.removeItem(atPath: dir.path + "/d/b.txt")
        var calls = 0
        let report = try XCTUnwrap(s.scan(shouldContinue: { calls += 1; return calls < 1 }).values.first)
        XCTAssertTrue(report.interrupted)
        XCTAssertEqual(try s.index.totalFileCount(), 2)
    }

    func testFileLimitAndSizeLimit() throws {
        let dir = try TempDir()
        for n in 1...5 { try dir.write("d/f\(n).txt", "file \(n)") }
        let s = try service(dir, limit: 3)
        try s.addFolder(dir.path + "/d")
        let report = try XCTUnwrap(s.scan().values.first)
        XCTAssertTrue(report.limitReached)
        XCTAssertEqual(try s.index.totalFileCount(), 3)

        try dir.write("big/huge.log", String(repeating: "a", count: Int(KnowledgeLimits.textFileBytes) + 1))
        let s2 = try service(dir)
        try s2.addFolder(dir.path + "/big")
        XCTAssertEqual(try s2.scan().values.first?.skipped, 1)
        XCTAssertEqual(try s2.index.skippedFiles().first?.skipReason, "larger than 5 MB")
    }

    func testBinaryFileWithTextExtensionIsNameOnly() throws {
        let dir = try TempDir()
        try FileManager.default.createDirectory(atPath: dir.path + "/d", withIntermediateDirectories: true)
        try Data([0x41, 0x00, 0x42]).write(to: URL(fileURLWithPath: dir.path + "/d/x.txt"))
        XCTAssertEqual(PlainTextExtractor().extract(path: dir.path + "/d/x.txt", size: 3), .nameOnly(reason: "not a text file"))
    }

    func testPDFPagesAreCited() throws {
        guard (try? PDFium.shared()) != nil else { throw XCTSkip("PDFium is not installed here") }
        let dir = try TempDir()
        try FileManager.default.createDirectory(atPath: dir.path + "/d", withIntermediateDirectories: true)
        try SamplePDF.make(texts: ["Cover page", "Warranty ends 2027", "Contacts"]).write(to: URL(fileURLWithPath: dir.path + "/d/manual.pdf"))
        let s = try service(dir)
        try s.addFolder(dir.path + "/d")
        try s.scan()
        let hit = try XCTUnwrap(s.index.search("warranty").first)
        XCTAssertEqual(hit.path, dir.path + "/d/manual.pdf")
        XCTAssertEqual(hit.page, 2)
    }

    func testPDFWithoutReaderIsNameOnly() throws {
        let extractor = PDFTextExtractor(engine: { throw PDFium.LoadError.notFound([]) })
        XCTAssertEqual(extractor.extract(path: "/x.pdf", size: 10), .nameOnly(reason: "PDF reader not installed"))
    }

    func testCrashedFileIsLeftAloneUntilItChanges() throws {
        let dir = try TempDir()
        try dir.write("d/bad.txt", "would crash")
        let s = try service(dir)
        let folder = try s.addFolder(dir.path + "/d")
        let path = dir.path + "/d/bad.txt"
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        let fingerprint = KnowledgeIndex.Fingerprint(size: (attributes[.size] as! NSNumber).int64Value,
                                                     modified: (attributes[.modificationDate] as! Date).timeIntervalSince1970,
                                                     contentHash: FolderScanner.hash(path, size: 11))
        try s.index.beginExtracting(path, folderId: folder.id, fingerprint: fingerprint)
        try s.index.recoverInterrupted()
        XCTAssertEqual(try s.scan().values.first?.unchanged, 1)
        XCTAssertEqual(try s.index.file(at: path)?.skipReason, KnowledgeIndex.crashedReason)
        try dir.write("d/bad.txt", "fixed now, longer")
        XCTAssertEqual(try s.scan().values.first?.updated, 1)
        XCTAssertNil(try s.index.file(at: path)?.skipReason)
    }

    func testOpenCreatesTheIndexFileInAppData() throws {
        let dir = try TempDir()
        try FileManager.default.createDirectory(atPath: dir.path + "/app", withIntermediateDirectories: true)
        let s = try KnowledgeService.open(appData: dir.path + "/app", home: dir.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.path + "/app/knowledge.sqlite"))
        XCTAssertGreaterThan(try s.index.sizeOnDisk(), 0)
    }
}

/// A temporary folder removed when the test ends. Paths use "/" on every platform.
final class TempDir {
    let path: String

    init() throws {
        let base = NSTemporaryDirectory().replacingOccurrences(of: "\\", with: "/")
        let p = KnowledgePaths.normalize(base + "/opknowledge-" + UUID().uuidString)
        try FileManager.default.createDirectory(atPath: p, withIntermediateDirectories: true)
        // Resolve /var -> /private/var on macOS so paths match what the walk reports.
        path = KnowledgePaths.normalize(URL(fileURLWithPath: p).resolvingSymlinksInPath().path)
    }

    deinit { try? FileManager.default.removeItem(atPath: path) }

    func write(_ relative: String, _ text: String) throws {
        let full = path + "/" + relative
        try FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: URL(fileURLWithPath: full))
    }
}
