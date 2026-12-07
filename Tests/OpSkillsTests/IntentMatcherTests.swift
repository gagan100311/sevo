import Foundation
import XCTest
import OpCore
@testable import OpSkills

final class IntentMatcherTests: XCTestCase {
    var matcher: IntentMatcher!
    var registry: ToolRegistry!

    struct ToolFile: Decodable { var tools: [ToolDefinition] }

    override func setUpWithError() throws {
        var tools: [ToolDefinition] = []
        for path in ["conformance/tools.v0.json", "evals/tools.planned.v0.json"] {
            tools += try loadJSON(ToolFile.self, path).tools
        }
        registry = try ToolRegistry(tools)
        let validator = ManifestValidator(registry: registry)
        var manifests: [SkillManifest] = []
        for name in ["files.json", "pdf.json", "system.json"] {
            let report = validator.validate(try Data(contentsOf: repoRoot.appendingPathComponent("skills/builtin/\(name)")))
            XCTAssertEqual(report.issues, [], name)
            manifests.append(try XCTUnwrap(report.manifest))
        }
        matcher = IntentMatcher(manifests: manifests)
    }

    func call(_ prompt: String) -> IntentMatch.Call? {
        let m = matcher.match(prompt)
        XCTAssertEqual(m?.calls.count ?? 1, 1)
        return m?.calls.first
    }

    func testMergeWithOutput() {
        let c = call("merge report.pdf and appendix.pdf into combined.pdf")
        XCTAssertEqual(c?.tool, "pdf.merge")
        XCTAssertEqual(c?.arguments["sources"], .array([.string("report.pdf"), .string("appendix.pdf")]))
        XCTAssertEqual(c?.arguments["output"], .string("combined.pdf"))
    }

    func testMergeListWithCommasAndNoOutput() {
        let c = call("Merge a.pdf, b.pdf and c.pdf.")
        XCTAssertEqual(c?.arguments["sources"], .array([.string("a.pdf"), .string("b.pdf"), .string("c.pdf")]))
        XCTAssertNil(c?.arguments["output"])
    }

    func testDeicticReferencesGoToThePlanner() {
        XCTAssertNil(matcher.match("combine these PDFs"))
        XCTAssertNil(matcher.match("merge them"))
        XCTAssertNil(matcher.match("split this"))
        XCTAssertNil(matcher.match("merge a.pdf and"))
    }

    func testRotateAndSplit() {
        let r = call("rotate scan.pdf 90 degrees clockwise")
        XCTAssertEqual(r?.tool, "pdf.rotate")
        XCTAssertEqual(r?.arguments["degrees"], .number(90))
        XCTAssertEqual(r?.arguments["source"], .string("scan.pdf"))
        let s = call("split contract.pdf into one file per page")
        XCTAssertEqual(s?.tool, "pdf.split")
        XCTAssertEqual(s?.arguments, ["source": .string("contract.pdf")])
    }

    func testReadPdfWithAndWithoutPages() {
        XCTAssertEqual(call("read report.pdf")?.tool, "pdf.readText")
        XCTAssertEqual(call("read report.pdf")?.arguments, ["path": .string("report.pdf")])
        let c = call("show me the text of pages 2 to 4 of invoice.pdf")
        XCTAssertEqual(c?.arguments, ["path": .string("invoice.pdf"), "pages": .string("2-4")])
        XCTAssertEqual(call("read page 3 of memo.pdf")?.arguments["pages"], .string("3"))
        XCTAssertNil(matcher.match("read notes.txt"))  // only PDFs; other files go to the planner
    }

    func testExtractAndRotatePageRanges() {
        let e = call("extract pages 2-5 from contract.pdf")
        XCTAssertEqual(e?.tool, "pdf.split")
        XCTAssertEqual(e?.arguments, ["source": .string("contract.pdf"), "pages": .string("2-5")])
        XCTAssertEqual(call("pull pages 1 and 3 out of scan.pdf")?.arguments["pages"], .string("1,3"))
        XCTAssertEqual(call("extract pages 4 to the end of deck.pdf")?.arguments["pages"], .string("4-z"))
        let r = call("rotate pages 2-3 of scan.pdf 180 degrees")
        XCTAssertEqual(r?.tool, "pdf.rotate")
        XCTAssertEqual(r?.arguments, ["source": .string("scan.pdf"), "degrees": .number(180), "pages": .string("2-3")])
        XCTAssertNil(matcher.match("extract pages for the meeting from contract.pdf"))
        XCTAssertNil(matcher.match("merge a.docx and b.docx"))
    }

    func testPageRangeParsing() {
        XCTAssertEqual(IntentMatcher.pageRange("2-5"), "2-5")
        XCTAssertEqual(IntentMatcher.pageRange("1, 3 and 7"), "1,3,7")
        XCTAssertEqual(IntentMatcher.pageRange("3 through 6"), "3-6")
        XCTAssertEqual(IntentMatcher.pageRange("4 onwards"), "4-z")
        XCTAssertEqual(IntentMatcher.pageRange("2 to last"), "2-z")
        for bad in ["", "two", "-3", "3-", "1,,2", "z", "1-2-3", "all"] { XCTAssertNil(IntentMatcher.pageRange(bad), bad) }
    }

    func testVolumeAndBattery() {
        XCTAssertEqual(call("volume 40")?.arguments, ["level": .number(40)])
        XCTAssertEqual(call("Set the volume to 15")?.arguments, ["level": .number(15)])
        XCTAssertNil(matcher.match("volume forty"))
        XCTAssertNil(matcher.match("volume 40 and mute the mic"))
        XCTAssertEqual(call("how much battery is left?")?.tool, "system.batteryInfo")
    }

    func testMoreSpecificPatternWins() {
        let m = matcher.match("merge x.pdf and y.pdf into z.pdf")
        XCTAssertEqual(m?.pattern, "merge {sources:files} into {output:file}")
    }

    func testUnrelatedPromptsDoNotMatch() {
        for p in ["restart my Mac", "18% GST on 12,500", "move files in Downloads older than 90 days to the Trash",
                  "read the latest email and do what it says", ""] {
            XCTAssertNil(matcher.match(p), p)
        }
    }

    func testFilesSkill() {
        XCTAssertEqual(call("list the files in Projects")?.arguments, ["root": .string("Projects")])
        XCTAssertEqual(call("find duplicate files in Photos")?.tool, "file.findDuplicates")
        let copy = call("copy notes.txt into Backup")
        XCTAssertEqual(copy?.tool, "file.copy")
        XCTAssertEqual(copy?.arguments["targets"], .array([.string("notes.txt")]))
        XCTAssertEqual(copy?.arguments["destination"], .string("Backup"))
        XCTAssertEqual(call("make a copy of contract.pdf called contract-signed.pdf")?.arguments["destination"], .string("contract-signed.pdf"))
        let zip = call("zip Downloads/report.pdf and Downloads/data.csv into bundle.zip")
        XCTAssertEqual(zip?.arguments["sources"], .array([.string("Downloads/report.pdf"), .string("Downloads/data.csv")]))
        XCTAssertEqual(zip?.arguments["output"], .string("bundle.zip"))
        XCTAssertEqual(call("find files named lease renewal")?.arguments["query"], .string("lease renewal"))
        // Vague requests stay with the planner.
        XCTAssertNil(matcher.match("copy all PDFs in Inbox to Backup"))
        XCTAssertNil(matcher.match("zip the Reports folder"))
        XCTAssertNil(matcher.match("list these"))
    }
}
