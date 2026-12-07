import Foundation
import XCTest
import OpCore
import OpJournal
@testable import OpSafety
@testable import OpTools

/// The M6 Files Skill tools, run through the executor like the planner would.
final class FilesSkillToolTests: XCTestCase {
    var dir = ""
    var work: String { dir + "/work" }
    let clock = LockedClock()

    override func setUpWithError() throws {
        dir = NSTemporaryDirectory() + "op-files-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: work + "/Inbox", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: work + "/Backup", withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(atPath: dir) }

    func write(_ name: String, _ text: String) throws { try Data(text.utf8).write(to: URL(fileURLWithPath: work + "/" + name)) }
    func read(_ name: String) -> String? { (try? Data(contentsOf: URL(fileURLWithPath: work + "/" + name))).map { String(decoding: $0, as: UTF8.self) } }
    func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: work + "/" + name) }

    func makeExecutor() throws -> (StepExecutor, Journal) {
        let fs = SimFS()
        let journal = try Journal(root: dir + "/journal", fileSystem: fs, now: { [clock] in clock.now })
        let exec = StepExecutor(taskId: "task-1", tools: FileTools.all(scope: FileScope(root: work), trash: FolderTrash(folder: dir + "/Trash"), fileSystem: fs),
                                confirmations: ConfirmationManager(now: { [clock] in clock.now }),
                                journal: journal, receipts: ReceiptChain(sink: MemoryReceiptSink()), now: { [clock] in clock.now })
        return (exec, journal)
    }

    func lit(_ s: String) -> PlannedArgument { .literal(.string(s)) }
    func lits(_ s: [String]) -> PlannedArgument { .literal(.array(s.map(JSONValue.string))) }

    func output(_ exec: StepExecutor, _ step: String) async throws -> JSONValue {
        let r = try await exec.execute(step)
        guard case .completed(_, let result) = r else { XCTFail("\(step) did not complete: \(r)"); return .null }
        return result.output
    }

    func strings(_ v: JSONValue?) -> [String] {
        guard case .array(let a)? = v else { return [] }
        return a.compactMap { if case .string(let s) = $0 { return s } else { return nil } }
    }

    // MARK: copy

    func testCopyIntoFolderKeepsOriginalAndUndoes() async throws {
        try write("Inbox/a.pdf", "A"); try write("Inbox/b.pdf", "B")
        let (exec, journal) = try makeExecutor()
        try await exec.propose(stepId: "s1", tool: "file.copy", arguments: ["targets": lits(["Inbox/a.pdf", "Inbox/b.pdf"]), "destination": lit("Backup")])
        guard case .completed(let receipt, _) = try await exec.execute("s1") else { return XCTFail() }
        XCTAssertEqual(receipt.riskLevel, .restorable)
        XCTAssertEqual(read("Backup/a.pdf"), "A")
        XCTAssertEqual(read("Inbox/a.pdf"), "A")
        let report = try await journal.restore(stepId: "s1")
        XCTAssertTrue(report.isComplete, "\(report.conflicts)")
        XCTAssertFalse(exists("Backup/a.pdf"))
        XCTAssertTrue(exists("Inbox/b.pdf"))
    }

    func testCopyOneFileToNewName() async throws {
        try write("report.txt", "r")
        let (exec, _) = try makeExecutor()
        try await exec.propose(stepId: "s1", tool: "file.copy", arguments: ["targets": lits(["report.txt"]), "destination": lit("report copy.txt")])
        _ = try await output(exec, "s1")
        XCTAssertEqual(read("report copy.txt"), "r")
    }

    func testCopyRefusesOverwriteAndSelfNesting() async throws {
        try write("Inbox/a.pdf", "A"); try write("Backup/a.pdf", "old")
        let (exec, _) = try makeExecutor()
        try await exec.propose(stepId: "s1", tool: "file.copy", arguments: ["targets": lits(["Inbox/a.pdf"]), "destination": lit("Backup")])
        guard case .denied = try await exec.execute("s1") else { return XCTFail() }
        XCTAssertEqual(read("Backup/a.pdf"), "old")
        try await exec.propose(stepId: "s2", tool: "file.copy", arguments: ["targets": lits(["Inbox"]), "destination": lit("Inbox")])
        guard case .denied = try await exec.execute("s2") else { return XCTFail() }
        try await exec.propose(stepId: "s3", tool: "file.copy", arguments: ["targets": lits(["Inbox/a.pdf"]), "destination": lit("../outside")])
        guard case .denied(let reason, _) = try await exec.execute("s3") else { return XCTFail() }
        XCTAssertTrue(reason.contains("outside"), reason)
    }

    // MARK: list, search, duplicates

    func testListShowsEntriesWithoutHiddenOrLinks() async throws {
        try write("Inbox/a.txt", "abc"); try write("Inbox/.DS_Store", "x")
        try FileManager.default.createSymbolicLink(atPath: work + "/Inbox/escape", withDestinationPath: "/etc")
        let (exec, _) = try makeExecutor()
        try await exec.propose(stepId: "s1", tool: "file.list", arguments: ["root": lit("Inbox")])
        guard case .object(let o) = try await output(exec, "s1"), case .array(let entries)? = o["entries"] else { return XCTFail() }
        XCTAssertEqual(entries.count, 1)
        guard case .object(let first) = entries[0] else { return XCTFail() }
        XCTAssertEqual(first["path"], .string("Inbox/a.txt"))
        XCTAssertEqual(first["size"], .number(3))
    }

    func testListOutputIsUntrustedSoNamesInControlArgumentsEscalate() async throws {
        // File names are text someone else chose: using one as a trash target needs confirmation.
        try write("Inbox/invoice.pdf", "x")
        let (exec, _) = try makeExecutor()
        try await exec.propose(stepId: "s1", tool: "file.list", arguments: ["root": lit("Inbox")])
        try await exec.propose(stepId: "s2", tool: "file.trash", arguments: ["targets": .reference(.init(fromStep: "s1", path: "entries[0].path"))])
        _ = try await output(exec, "s1")
        guard case .needsConfirmation(_, let decision, _) = try await exec.execute("s2") else { return XCTFail() }
        XCTAssertTrue(decision.escalations.contains { $0.reason == .untrustedControlArgument })
        XCTAssertTrue(exists("Inbox/invoice.pdf"))
    }

    func testSearchByNameGlobAndContent() async throws {
        try write("Inbox/Invoice-March.pdf", "x")
        try write("Inbox/notes.md", "Meeting with Halvorsen about the invoice total.")
        try write("Inbox/other.txt", "nothing here")
        let (exec, _) = try makeExecutor()
        // The pattern search runs first: once a listing that names "Inbox" has been read, a literal
        // "Inbox" in a control argument counts as untrusted (the text-overlap backstop).
        try await exec.propose(stepId: "s2", tool: "file.search", arguments: ["query": lit("*.PDF"), "root": lit("Inbox")])
        try await exec.propose(stepId: "s1", tool: "file.search", arguments: ["query": lit("invoice")])
        guard case .object(let o2) = try await output(exec, "s2"), case .array(let m2)? = o2["matches"] else { return XCTFail() }
        XCTAssertEqual(m2.count, 1)
        guard case .object(let o) = try await output(exec, "s1"), case .array(let matches)? = o["matches"] else { return XCTFail() }
        let found = matches.compactMap { m -> String? in if case .object(let x) = m, case .string(let p)? = x["path"] { return p }; return nil }
        XCTAssertEqual(Set(found), ["Inbox/Invoice-March.pdf", "Inbox/notes.md"])
    }

    func testGlob() {
        XCTAssertTrue(SearchFilesTool.nameMatches("Scan 2026-12.PDF", "scan*.pdf"))
        XCTAssertTrue(SearchFilesTool.nameMatches("a1.txt", "a?.txt"))
        XCTAssertFalse(SearchFilesTool.nameMatches("a12.txt", "a?.txt"))
        XCTAssertTrue(SearchFilesTool.nameMatches("Budget.xlsx", "udg"))
    }

    func testFindDuplicatesGroupsByContentAndChangesNothing() async throws {
        try write("Inbox/a.jpg", "same bytes"); try write("Backup/a copy.jpg", "same bytes")
        try write("Inbox/b.jpg", "same size!"); try write("Inbox/empty1", ""); try write("Inbox/empty2", "")
        let (exec, _) = try makeExecutor()
        try await exec.propose(stepId: "s1", tool: "file.findDuplicates", arguments: ["root": lit(".")])
        guard case .object(let o) = try await output(exec, "s1"), case .array(let groups)? = o["groups"] else { return XCTFail() }
        XCTAssertEqual(groups.count, 1, "same size but different content is not a duplicate; empty files are ignored")
        guard case .object(let g) = groups[0] else { return XCTFail() }
        XCTAssertEqual(strings(g["files"]), ["Backup/a copy.jpg", "Inbox/a.jpg"])
        XCTAssertEqual(o["duplicateBytes"], .number(10))
        XCTAssertTrue(exists("Inbox/a.jpg") && exists("Backup/a copy.jpg"))
    }

    // MARK: compress

    func testCompressFolderWritesValidZipAndUndoes() async throws {
        try FileManager.default.createDirectory(atPath: work + "/Inbox/sub", withIntermediateDirectories: true)
        try write("Inbox/a.txt", String(repeating: "hello zip ", count: 50))
        try write("Inbox/sub/b.txt", "b")
        let (exec, journal) = try makeExecutor()
        try await exec.propose(stepId: "s1", tool: "file.compress", arguments: ["sources": lits(["Inbox"])])
        guard case .object(let o) = try await output(exec, "s1") else { return XCTFail() }
        XCTAssertEqual(o["path"], .string("Inbox.zip"))
        XCTAssertEqual(o["files"], .number(2))
        let zip = try XCTUnwrap(FileManager.default.contents(atPath: work + "/Inbox.zip"))
        let names = try ZipReader.names(zip)
        XCTAssertEqual(names, ["Inbox/", "Inbox/a.txt", "Inbox/sub/", "Inbox/sub/b.txt"])
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: work).contains { $0.contains(".partial-") })
        // The system's unzip checks every entry's CRC (deflated on macOS, stored elsewhere).
        if FileManager.default.isExecutableFile(atPath: "/usr/bin/unzip") {
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-tq", work + "/Inbox.zip"]
        try unzip.run(); unzip.waitUntilExit()
        XCTAssertEqual(unzip.terminationStatus, 0)
        }
        #if canImport(Compression)
        XCTAssertLessThan(zip.count, 500, "repetitive text is deflated")
        #endif
        _ = try await journal.restore(stepId: "s1")
        XCTAssertFalse(exists("Inbox.zip"))
        XCTAssertTrue(exists("Inbox/sub/b.txt"))
    }

    func testCompressTwoFilesWithOutputNameAndRefusesExisting() async throws {
        try write("a.txt", "a"); try write("b.txt", "b")
        let (exec, _) = try makeExecutor()
        try await exec.propose(stepId: "s1", tool: "file.compress", arguments: ["sources": lits(["a.txt", "b.txt"]), "output": lit("Backup/pair")])
        guard case .object(let o) = try await output(exec, "s1") else { return XCTFail() }
        XCTAssertEqual(o["path"], .string("Backup/pair.zip"))
        XCTAssertEqual(try ZipReader.names(try XCTUnwrap(FileManager.default.contents(atPath: work + "/Backup/pair.zip"))), ["a.txt", "b.txt"])
        try await exec.propose(stepId: "s2", tool: "file.compress", arguments: ["sources": lits(["a.txt"]), "output": lit("Backup/pair.zip")])
        guard case .denied = try await exec.execute("s2") else { return XCTFail() }
    }

    func testCompressSkipsLinksOutOfScope() async throws {
        try write("Inbox/a.txt", "a")
        try FileManager.default.createSymbolicLink(atPath: work + "/Inbox/passwd", withDestinationPath: "/etc/passwd")
        let (exec, _) = try makeExecutor()
        try await exec.propose(stepId: "s1", tool: "file.compress", arguments: ["sources": lits(["Inbox"]), "output": lit("out.zip")])
        _ = try await output(exec, "s1")
        XCTAssertEqual(try ZipReader.names(try XCTUnwrap(FileManager.default.contents(atPath: work + "/out.zip"))), ["Inbox/", "Inbox/a.txt"])
    }

    func testCRC32() {
        XCTAssertEqual(ZipWriter.crc32(Data("123456789".utf8)), 0xCBF4_3926)
    }
}

/// Reads the central directory back and checks every local header's CRC for stored entries.
enum ZipReader {
    struct Bad: Error {}

    static func u16(_ d: Data, _ i: Int) -> Int { Int(d[d.startIndex + i]) | Int(d[d.startIndex + i + 1]) << 8 }
    static func u32(_ d: Data, _ i: Int) -> Int { u16(d, i) | u16(d, i + 2) << 16 }

    static func names(_ d: Data) throws -> [String] {
        guard d.count >= 22, u32(d, d.count - 22) == 0x0605_4b50 else { throw Bad() }
        let count = u16(d, d.count - 12)
        var p = u32(d, d.count - 6)
        var names: [String] = []
        for _ in 0..<count {
            guard u32(d, p) == 0x0201_4b50 else { throw Bad() }
            let method = u16(d, p + 10), crc = u32(d, p + 16), size = u32(d, p + 20)
            let n = u16(d, p + 28), extra = u16(d, p + 30), comment = u16(d, p + 32), local = u32(d, p + 42)
            names.append(String(decoding: d[(d.startIndex + p + 46)..<(d.startIndex + p + 46 + n)], as: UTF8.self))
            guard u32(d, local) == 0x0403_4b50 else { throw Bad() }
            if method == 0 {
                let start = local + 30 + u16(d, local + 26) + u16(d, local + 28)
                guard ZipWriter.crc32(d[(d.startIndex + start)..<(d.startIndex + start + size)]) == UInt32(crc) else { throw Bad() }
            }
            p += 46 + n + extra + comment
        }
        return names
    }
}
