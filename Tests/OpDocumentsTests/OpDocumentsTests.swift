import Foundation
import XCTest
import OpCore
import OpJournal
@testable import OpDocuments
@testable import OpSafety
import OpTools

/// Writes a small valid PDF with `pages` pages; page n shows the text "Page n".
enum TestPDF {
    static func make(pages: Int) -> Data {
        var objects: [String] = []
        let kids = (0..<pages).map { "\(3 + $0 * 2) 0 R" }.joined(separator: " ")
        objects.append("<< /Type /Catalog /Pages 2 0 R >>")
        objects.append("<< /Type /Pages /Kids [\(kids)] /Count \(pages) >>")
        for n in 0..<pages {
            let content = "BT /F1 24 Tf 72 720 Td (Page \(n + 1)) Tj ET"
            objects.append("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents \(4 + n * 2) 0 R /Resources << /Font << /F1 << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> >> >> >>")
            objects.append("<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream")
        }
        var out = "%PDF-1.4\n"
        var offsets: [Int] = []
        for (i, body) in objects.enumerated() {
            offsets.append(out.utf8.count)
            out += "\(i + 1) 0 obj\n\(body)\nendobj\n"
        }
        let xref = out.utf8.count
        out += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for o in offsets { out += String(format: "%010d 00000 n \n", o) }
        out += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        return Data(out.utf8)
    }
}

final class OpDocumentsTests: XCTestCase {
    var dir = ""
    var work: String { dir + "/work" }
    let clock = LockedTestClock()

    override func setUpWithError() throws {
        dir = NSTemporaryDirectory() + "op-pdf-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: work + "/Out", withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(atPath: dir) }

    func pdf(_ name: String, pages: Int) throws { try TestPDF.make(pages: pages).write(to: URL(fileURLWithPath: work + "/" + name)) }
    func pages(_ name: String) throws -> Int { try QPDF.pageCount(work + "/" + name) }
    func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: work + "/" + name) }
    func lit(_ s: String) -> PlannedArgument { .literal(.string(s)) }
    func lits(_ s: [String]) -> PlannedArgument { .literal(.array(s.map(JSONValue.string))) }

    func makeExecutor() throws -> (StepExecutor, Journal) {
        let fs = LocalFileSystem()
        let journal = try Journal(root: dir + "/journal", fileSystem: fs, now: { [clock] in clock.now })
        let exec = StepExecutor(taskId: "task-1", tools: PDFTools.all(scope: FileScope(root: work), fileSystem: fs),
                                confirmations: ConfirmationManager(now: { [clock] in clock.now }),
                                journal: journal, receipts: ReceiptChain(sink: MemoryReceiptSink()), now: { [clock] in clock.now })
        return (exec, journal)
    }

    func completed(_ exec: StepExecutor, _ step: String) async throws -> (ActionReceipt, JSONValue)? {
        let r = try await exec.execute(step)
        guard case .completed(let receipt, let result) = r else { XCTFail("\(step): \(r)"); return nil }
        return (receipt, result.output)
    }

    func testBundledQPDFVersionAndPageCount() throws {
        XCTAssertEqual(QPDF.version, "12.4.3")
        try pdf("three.pdf", pages: 3)
        XCTAssertEqual(try pages("three.pdf"), 3)
    }

    func testNotAPDFAndDamagedFiles() throws {
        try Data("hello".utf8).write(to: URL(fileURLWithPath: work + "/fake.pdf"))
        XCTAssertThrowsError(try QPDF.pageCount(work + "/fake.pdf"))
    }

    func testPageRanges() throws {
        XCTAssertEqual(try PageRange("1-3,5", pageCount: 6).pages, [1, 2, 3, 5])
        XCTAssertEqual(try PageRange("2-z", pageCount: 4).pages, [2, 3, 4])
        XCTAssertEqual(try PageRange(" 4 ", pageCount: 4).pages, [4])
        XCTAssertThrowsError(try PageRange("0", pageCount: 4))
        XCTAssertThrowsError(try PageRange("7", pageCount: 4)) { XCTAssertEqual($0 as? PDFToolError, .pageOutOfRange("7", 4)) }
        XCTAssertThrowsError(try PageRange("1-2-3", pageCount: 4))
        XCTAssertThrowsError(try PageRange("--help", pageCount: 4))
        XCTAssertThrowsError(try PageRange("@x", pageCount: 4))
    }

    func testMergeKeepsOriginalsAndUndoes() async throws {
        try pdf("report.pdf", pages: 3); try pdf("appendix.pdf", pages: 2)
        let (exec, journal) = try makeExecutor()
        try await exec.propose(stepId: "s1", tool: "pdf.merge", arguments: ["sources": lits(["report.pdf", "appendix.pdf"]), "output": lit("combined.pdf")])
        guard let (receipt, output) = try await completed(exec, "s1") else { return }
        XCTAssertEqual(receipt.riskLevel, .restorable)
        XCTAssertEqual(output, .object(["path": .string("combined.pdf"), "pages": .number(5)]))
        XCTAssertEqual(try pages("combined.pdf"), 5)
        XCTAssertEqual(try pages("report.pdf"), 3)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: work).contains { $0.hasPrefix(".op-partial") })
        let report = try await journal.restore(stepId: "s1")
        XCTAssertTrue(report.isComplete, "\(report.conflicts)")
        XCTAssertFalse(exists("combined.pdf"))
    }

    func testMergeWithoutOutputPicksAnUnusedName() async throws {
        try pdf("a.pdf", pages: 1); try pdf("b.pdf", pages: 1); try pdf("Merged.pdf", pages: 1)
        let (exec, _) = try makeExecutor()
        try await exec.propose(stepId: "s1", tool: "pdf.merge", arguments: ["sources": lits(["a.pdf", "b.pdf"])])
        guard let (_, output) = try await completed(exec, "s1") else { return }
        XCTAssertEqual(output, .object(["path": .string("Merged 2.pdf"), "pages": .number(2)]))
    }

    func testMergeRefusals() async throws {
        try pdf("a.pdf", pages: 1); try pdf("b.pdf", pages: 1)
        try Data("not a pdf".utf8).write(to: URL(fileURLWithPath: work + "/notes.txt"))
        let (exec, _) = try makeExecutor()
        try await exec.propose(stepId: "s1", tool: "pdf.merge", arguments: ["sources": lits(["a.pdf", "notes.txt"])])
        guard case .denied(let r1, _) = try await exec.execute("s1") else { return XCTFail() }
        XCTAssertTrue(r1.contains("not a PDF"), r1)
        try await exec.propose(stepId: "s2", tool: "pdf.merge", arguments: ["sources": lits(["a.pdf", "b.pdf"]), "output": lit("a.pdf")])
        guard case .denied = try await exec.execute("s2") else { return XCTFail() }
        try await exec.propose(stepId: "s3", tool: "pdf.merge", arguments: ["sources": lits(["a.pdf", "b.pdf"]), "output": lit("../escape.pdf")])
        guard case .denied(let r3, _) = try await exec.execute("s3") else { return XCTFail() }
        XCTAssertTrue(r3.contains("outside"), r3)
        try await exec.propose(stepId: "s4", tool: "pdf.merge", arguments: ["sources": lits(["a.pdf"])])
        guard case .denied = try await exec.execute("s4") else { return XCTFail() }
    }

    func testSplitOneFilePerPage() async throws {
        try pdf("contract.pdf", pages: 3)
        let (exec, journal) = try makeExecutor()
        try await exec.propose(stepId: "s1", tool: "pdf.split", arguments: ["source": lit("contract.pdf")])
        guard let (_, output) = try await completed(exec, "s1") else { return }
        XCTAssertEqual(output, .object(["files": .array(["contract-1.pdf", "contract-2.pdf", "contract-3.pdf"].map(JSONValue.string))]))
        for n in 1...3 { XCTAssertEqual(try pages("contract-\(n).pdf"), 1) }
        XCTAssertTrue(exists("contract.pdf"))
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: work).contains { $0.hasPrefix(".op-partial") })
        _ = try await journal.restore(stepId: "s1")
        XCTAssertFalse(exists("contract-1.pdf"))
    }

    func testSplitNumbersWithPadding() async throws {
        try pdf("handbook.pdf", pages: 10)
        let (exec, _) = try makeExecutor()
        try await exec.propose(stepId: "s1", tool: "pdf.split", arguments: ["source": lit("handbook.pdf"), "outputDirectory": lit("Out")])
        guard let (_, output) = try await completed(exec, "s1"), case .object(let o) = output, case .array(let files)? = o["files"] else { return XCTFail() }
        XCTAssertEqual(files.first, .string("Out/handbook-01.pdf"))
        XCTAssertEqual(files.last, .string("Out/handbook-10.pdf"))
        XCTAssertTrue(exists("Out/handbook-07.pdf"))
    }

    func testSplitPageRangeIntoOneFile() async throws {
        try pdf("deck.pdf", pages: 5)
        let (exec, _) = try makeExecutor()
        try await exec.propose(stepId: "s1", tool: "pdf.split", arguments: ["source": lit("deck.pdf"), "pages": lit("1-3")])
        guard let (_, output) = try await completed(exec, "s1") else { return }
        XCTAssertEqual(output, .object(["files": .array([.string("deck pages 1-3.pdf")])]))
        XCTAssertEqual(try pages("deck pages 1-3.pdf"), 3)
        try await exec.propose(stepId: "s2", tool: "pdf.split", arguments: ["source": lit("deck.pdf"), "pages": lit("4-9")])
        guard case .denied(let reason, _) = try await exec.execute("s2") else { return XCTFail() }
        XCTAssertTrue(reason.contains("only 5 pages"), reason)
    }

    func testRotateInPlaceAndRestore() async throws {
        try pdf("scan.pdf", pages: 2)
        let before = try Data(contentsOf: URL(fileURLWithPath: work + "/scan.pdf"))
        let (exec, journal) = try makeExecutor()
        try await exec.propose(stepId: "s1", tool: "pdf.rotate", arguments: ["source": lit("scan.pdf"), "degrees": .literal(.number(90)), "pages": lit("2")])
        guard let (receipt, _) = try await completed(exec, "s1") else { return }
        XCTAssertEqual(receipt.journalEntryIds.count, 1)
        let after = String(decoding: try Data(contentsOf: URL(fileURLWithPath: work + "/scan.pdf")), as: UTF8.self)
        XCTAssertEqual(after.components(separatedBy: "/Rotate 90").count - 1, 1, "only page 2 turned")
        XCTAssertEqual(try pages("scan.pdf"), 2)
        _ = try await journal.restore(stepId: "s1")
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: work + "/scan.pdf")), before)
    }

    func testRotateRejectsOddAngles() async throws {
        try pdf("scan.pdf", pages: 1)
        let (exec, _) = try makeExecutor()
        try await exec.propose(stepId: "s1", tool: "pdf.rotate", arguments: ["source": lit("scan.pdf"), "degrees": .literal(.number(45))])
        guard case .denied(let reason, _) = try await exec.execute("s1") else { return XCTFail() }
        XCTAssertTrue(reason.contains("90, 180 or 270"), reason)
    }

    func testPreviewCountsPages() throws {
        try pdf("a.pdf", pages: 2); try pdf("b.pdf", pages: 4)
        let diff = try MergePDFTool(scope: FileScope(root: work)).preview(["sources": .array([.string("a.pdf"), .string("b.pdf")]), "output": .string("ab.pdf")])
        XCTAssertEqual(diff.changes.first?.after, "6 pages from 2 PDFs")
        XCTAssertEqual(diff.changes.first?.object.path, "ab.pdf")
    }
}

/// pdf.readText through the executor, with the pinned PDFium build from
/// scripts/fetch_pdfium.py (vendor/pdfium/<platform>; CI fetches it before testing).
final class ReadPDFTextTests: XCTestCase {
    var dir = ""
    var work: String { dir + "/work" }
    let clock = LockedTestClock()

    override func setUpWithError() throws {
        dir = NSTemporaryDirectory() + "op-pdftext-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
        try TestPDF.make(pages: 3).write(to: URL(fileURLWithPath: work + "/memo.pdf"))
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(atPath: dir) }

    func executor(engine: (@Sendable () throws -> PDFium)? = nil) throws -> StepExecutor {
        let scope = FileScope(root: work)
        let tool = engine.map { ReadPDFTextTool(scope: scope, engine: $0) } ?? ReadPDFTextTool(scope: scope)
        return StepExecutor(taskId: "task-1", tools: [tool], confirmations: ConfirmationManager(now: { [clock] in clock.now }),
                            journal: nil, receipts: ReceiptChain(sink: MemoryReceiptSink()), now: { [clock] in clock.now })
    }

    func testPDFiumLoads() throws {
        let lib = try PDFium.shared()
        XCTAssertTrue(lib.path.hasSuffix(PDFium.libraryName), lib.path)
    }

    func testReadsAllPagesAsUntrustedLocalFile() async throws {
        let exec = try executor()
        try await exec.propose(stepId: "s1", tool: "pdf.readText", arguments: ["path": .literal(.string("memo.pdf"))])
        let r = try await exec.execute("s1")
        guard case .completed(let receipt, let result) = r, case .object(let o) = result.output else { return XCTFail("\(r)") }
        XCTAssertEqual(receipt.riskLevel, .readOnly)
        XCTAssertEqual(o["pageCount"], .number(3))
        guard case .string(let text)? = o["text"] else { return XCTFail() }
        XCTAssertTrue(text.contains("Page 1") && text.contains("Page 3"), text)
        XCTAssertEqual(o["noText"], .bool(false))
        XCTAssertEqual(result.origins, [.localFile])
        XCTAssertEqual(result.sources.first?.path, "memo.pdf")
    }

    func testReadsSomePages() async throws {
        let exec = try executor()
        try await exec.propose(stepId: "s1", tool: "pdf.readText", arguments: ["path": .literal(.string("memo.pdf")), "pages": .literal(.string("2"))])
        guard case .completed(_, let result) = try await exec.execute("s1"), case .object(let o) = result.output,
              case .string(let text)? = o["text"] else { return XCTFail() }
        XCTAssertEqual(text, "Page 2")
    }

    func testMissingEngineIsReportedNotHidden() async throws {
        let exec = try executor(engine: { throw PDFium.LoadError.notFound(["/nowhere/libpdfium"]) })
        try await exec.propose(stepId: "s1", tool: "pdf.readText", arguments: ["path": .literal(.string("memo.pdf"))])
        let r = try await exec.execute("s1")
        guard case .failed(_, let reason) = r else { return XCTFail("\(r)") }
        XCTAssertTrue(reason.contains("PDFium is not installed"), reason)
    }
}

final class LockedTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var t = Date(timeIntervalSince1970: 1_796_000_000)
    var now: Date { lock.lock(); defer { lock.unlock() }; return t }
}
