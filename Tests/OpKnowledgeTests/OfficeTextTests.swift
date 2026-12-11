import Foundation
import XCTest
@testable import OpKnowledge

final class OfficeTextTests: XCTestCase {
    func write(_ data: Data, _ name: String) throws -> (String, Int64) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("office-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent(name)
        try data.write(to: url)
        return (url.path, Int64(data.count))
    }

    func chunks(_ e: Extraction) -> [KnowledgeChunk] {
        if case .chunks(let c) = e { return c }
        XCTFail("expected chunks, got \(e)")
        return []
    }

    func testWordParagraphsAndEntities() throws {
        let (path, size) = try write(OfficeFixture.docx(paragraphs: ["Lease renewal: 1 March 2027", "Smith & Sons <tenant>"]), "lease.docx")
        let c = chunks(ExtractorSet().extract(path: path, size: size))
        XCTAssertEqual(c.count, 1)
        XCTAssertTrue(c[0].text.contains("Lease renewal: 1 March 2027\nSmith & Sons <tenant>"), c[0].text)
        XCTAssertEqual(ExtractorSet.kind(of: path), "office")
    }

    func testExcelSheetsInWorkbookOrderWithSharedStringsAndNumbers() throws {
        let data = OfficeFixture.xlsx(sheets: [("Budget", [["Item", "Cost"], ["Rent", "1200"], ["Power", "85.5"]]),
                                               ("Notes", [["Owner", "Priya"]])])
        let (path, size) = try write(data, "budget.xlsx")
        let c = chunks(OfficeTextExtractor().extract(path: path, size: size))
        XCTAssertEqual(c.map(\.page), [1, 2])
        XCTAssertEqual(c[0].text, "Sheet: Budget\nItem\tCost\nRent\t1200\nPower\t85.5")
        XCTAssertEqual(c[1].text, "Sheet: Notes\nOwner\tPriya")
    }

    func testPowerPointSlidesInNumberOrderWithNotes() throws {
        let slides: [(lines: [String], notes: String?)] = (1...11).map { (["Slide \($0) title"], $0 == 2 ? "Mention the Q3 target" : nil) }
        let (path, size) = try write(OfficeFixture.pptx(slides: slides), "deck.pptx")
        let c = chunks(OfficeTextExtractor().extract(path: path, size: size))
        XCTAssertEqual(c.map(\.page), Array(1...11))  // slide10 after slide9, not after slide1
        XCTAssertEqual(c[1].text, "Slide 2 title\nNotes: Mention the Q3 target")
    }

    func testStoredEntriesWork() throws {
        let data = OfficeFixture.zip([("word/document.xml", "<w:document><w:body><w:p><w:r><w:t>stored text</w:t></w:r></w:p></w:body></w:document>")], store: true)
        let (path, size) = try write(data, "s.docx")
        XCTAssertEqual(chunks(OfficeTextExtractor().extract(path: path, size: size)).first?.text, "stored text")
    }

    func testBrokenEncryptedAndEmptyFilesAreNameOnly() throws {
        let (junk, junkSize) = try write(Data("not a zip at all".utf8), "junk.docx")
        XCTAssertEqual(OfficeTextExtractor().extract(path: junk, size: junkSize), .nameOnly(reason: "could not be read"))
        var ole = Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1])
        ole.append(Data(repeating: 0, count: 600))
        let (enc, encSize) = try write(ole, "secret.xlsx")
        XCTAssertEqual(OfficeTextExtractor().extract(path: enc, size: encSize), .nameOnly(reason: "password protected"))
        let (empty, emptySize) = try write(OfficeFixture.docx(paragraphs: []), "empty.docx")
        XCTAssertEqual(OfficeTextExtractor().extract(path: empty, size: emptySize), .nameOnly(reason: "no text"))
        XCTAssertEqual(OfficeTextExtractor().extract(path: empty, size: OfficeTextExtractor.fileBytes + 1), .nameOnly(reason: "larger than 100 MB"))
    }

    func testDeclaredSizeLiesAreRefused() throws {
        // A part that inflates past its declared size (a zip bomb pattern) is not read.
        let big = String(repeating: "<w:t>aaaa</w:t>", count: 10_000)
        var data = [UInt8](OfficeFixture.zip([("word/document.xml", big)]))
        // Patch the central directory's uncompressed size to 100 bytes.
        let central = data.indices.dropLast(3).first { data[$0] == 0x50 && data[$0 + 1] == 0x4B && data[$0 + 2] == 1 && data[$0 + 3] == 2 }!
        data[central + 24] = 100; data[central + 25] = 0; data[central + 26] = 0; data[central + 27] = 0
        let zip = try XCTUnwrap(ZipArchive(Data(data)))
        XCTAssertNil(zip.bytes("word/document.xml"))
    }

    func testXMLScanner() {
        XCTAssertEqual(XMLText.decode("a &amp; b &lt;c&gt; &#65;&#x42; &bogus; &"), "a & b <c> AB &bogus; &")
        XCTAssertEqual(XMLText.runs("<x><!-- <t>no</t> --><t>yes</t><t><![CDATA[<raw> & ]]></t></x>", textTag: "t", breaks: [:]), "yes<raw> & ")
        XCTAssertEqual(XMLText.elements("<cols><col/></cols><c r=\"A1\"><v>1</v></c><c r=\"B1\"/>", named: "c"), ["<v>1</v>", ""])
        XCTAssertEqual(XMLText.tags("<sheet name=\"Q&amp;A\" r:id='rId2'/>", named: "sheet"), [["name": "Q&A", "r:id": "rId2"]])
    }

    func testOfficeFilesAreSearchable() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("office-index-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try OfficeFixture.xlsx(sheets: [("Vendors", [["Vendor", "Contact"], ["Northwind Traders", "Asha Rao"]])])
            .write(to: dir.appendingPathComponent("vendors.xlsx"))
        try OfficeFixture.pptx(slides: [(["Roadmap"], nil), (["Launch in Pune", "Budget approved"], nil)])
            .write(to: dir.appendingPathComponent("plan.pptx"))
        let index = try KnowledgeIndex(path: dir.appendingPathComponent("k.sqlite").path)
        let service = KnowledgeService(index: index, scanner: FolderScanner(rules: ScanRules(excludedRoots: [])))
        _ = try service.addFolder(dir.path)
        _ = try service.scan()
        let vendor = try index.search("Northwind contact")
        XCTAssertEqual(vendor.first.map { ($0.path as NSString).lastPathComponent }, "vendors.xlsx")
        let launch = try index.search("launch Pune")
        XCTAssertEqual(launch.first?.page, 2)
    }
}
