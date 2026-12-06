import Foundation
import XCTest
import OpCore
@testable import OpSkills

final class ManifestValidatorTests: XCTestCase {
    var validator: ManifestValidator!

    override func setUpWithError() throws {
        var tools: [ToolDefinition] = []
        for name in ["tool-file-trash.json", "tool-file-delete-permanent.json", "tool-pdf-merge.json"] {
            tools.append(try loadJSON(ToolDefinition.self, "contracts/examples/\(name)"))
        }
        validator = ManifestValidator(registry: try ToolRegistry(tools))
    }

    func data(_ path: String) throws -> Data { try Data(contentsOf: repoRoot.appendingPathComponent(path)) }

    /// The example manifest, decoded as a mutable dictionary for building variants.
    func baseManifest() throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: data("contracts/examples/skill-pdf-tools.json")) as! [String: Any]
    }

    func validate(_ object: [String: Any]) throws -> ManifestReport {
        validator.validate(try JSONSerialization.data(withJSONObject: object))
    }

    func testExampleManifestIsValid() throws {
        let report = validator.validate(try data("contracts/examples/skill-pdf-tools.json"))
        XCTAssertEqual(report.issues, [])
        XCTAssertTrue(report.isValid)
    }

    func testScriptKeyIsRejected() throws {
        let report = validator.validate(try data("contracts/examples/invalid-skill-with-script.json"))
        XCTAssertFalse(report.isValid)
        XCTAssertTrue(report.issues.contains(.unknownKey(path: "script")))
    }

    func testNestedUnknownKeyIsRejected() throws {
        var m = try baseManifest()
        var intents = m["intents"] as! [[String: Any]]
        var plan = intents[0]["plan"] as! [[String: Any]]
        plan[0]["exec"] = "open -a Terminal"
        intents[0]["plan"] = plan
        m["intents"] = intents
        XCTAssertTrue(try validate(m).issues.contains(.unknownKey(path: "intents[0].plan[0].exec")))
    }

    func testOverPrivilegedSkillIsRejected() throws {
        var m = try baseManifest()
        m["permissions"] = ["requested": ["fileRead", "fileWrite", "accessibility"]]
        XCTAssertEqual(try validate(m).issues, [.unusedPermission(.accessibility)])
    }

    func testUnderPrivilegedSkillIsRejected() throws {
        var m = try baseManifest()
        m["permissions"] = ["requested": ["fileRead"]]
        XCTAssertEqual(try validate(m).issues, [.missingPermission(tool: "pdf.merge", permission: .fileWrite)])
    }

    func testNetworkNeedsDomains() throws {
        var m = try baseManifest()
        m["permissions"] = ["requested": ["fileRead", "fileWrite"], "networkDomains": ["example.org"]]
        XCTAssertTrue(try validate(m).issues.contains(.domainsWithoutNetworkPermission))
    }

    func testUnknownToolIsRejected() throws {
        var m = try baseManifest()
        m["tools"] = [["id": "pdf.merge", "versionRange": "^0.1.0"], ["id": "shell.run", "versionRange": "*"]]
        XCTAssertTrue(try validate(m).issues.contains(.unknownTool("shell.run")))
    }

    func testVersionRangeIsEnforced() throws {
        var m = try baseManifest()
        m["tools"] = [["id": "pdf.merge", "versionRange": "^1.0.0"]]
        XCTAssertTrue(try validate(m).issues.contains(.toolVersionOutOfRange(tool: "pdf.merge", version: "0.1.0", range: "^1.0.0")))
    }

    func testEditionMismatchIsRejected() throws {
        var m = try baseManifest()
        m["tools"] = [["id": "pdf.merge", "versionRange": "^0.1.0"], ["id": "file.deletePermanent", "versionRange": "^0.1.0"]]
        let issues = try validate(m).issues
        XCTAssertTrue(issues.contains(.editionNotSupported(tool: "file.deletePermanent", edition: .appStore)))
    }

    func testStepUsingUndeclaredToolIsRejected() throws {
        var m = try baseManifest()
        var intents = m["intents"] as! [[String: Any]]
        intents[0]["plan"] = [["step": "wipe", "tool": "file.deletePermanent", "arguments": ["targets": ["slot": "sources"]]]]
        m["intents"] = intents
        XCTAssertTrue(try validate(m).issues.contains(.toolNotDeclared(step: "wipe", tool: "file.deletePermanent")))
    }

    func testArgumentChecks() throws {
        var m = try baseManifest()
        var intents = m["intents"] as! [[String: Any]]
        intents[0]["plan"] = [[
            "step": "merge", "tool": "pdf.merge",
            "arguments": [
                "sources": ["slot": "nope"],
                "force": ["literal": true],
                "output": ["slot": "output", "literal": "x.pdf"],
            ],
        ]]
        m["intents"] = intents
        let issues = try validate(m).issues
        XCTAssertTrue(issues.contains(.unknownSlot(step: "merge", slot: "nope")))
        XCTAssertTrue(issues.contains(.unknownArgument(step: "merge", argument: "force")))
        XCTAssertTrue(issues.contains(.invalidArgumentSource(step: "merge", argument: "output")))
    }

    func testMissingRequiredArgument() throws {
        var m = try baseManifest()
        var intents = m["intents"] as! [[String: Any]]
        intents[0]["plan"] = [["step": "merge", "tool": "pdf.merge", "arguments": ["sources": ["slot": "sources"]]]]
        m["intents"] = intents
        XCTAssertEqual(try validate(m).issues, [.missingRequiredArgument(step: "merge", argument: "output")])
    }

    func testForwardStepReferenceIsRejected() throws {
        var m = try baseManifest()
        var intents = m["intents"] as! [[String: Any]]
        intents[0]["plan"] = [
            ["step": "first", "tool": "pdf.merge", "arguments": ["sources": ["fromStep": "second", "output": "files"], "output": ["literal": "a.pdf"]]],
            ["step": "second", "tool": "pdf.merge", "arguments": ["sources": ["slot": "sources"], "output": ["literal": "b.pdf"]]],
        ]
        m["intents"] = intents
        XCTAssertEqual(try validate(m).issues, [.unknownOrLaterStep(step: "first", reference: "second")])
    }

    func testTooFewExamples() throws {
        var m = try baseManifest()
        var intents = m["intents"] as! [[String: Any]]
        intents[0]["examples"] = ["merge"]
        m["intents"] = intents
        XCTAssertEqual(try validate(m).issues, [.tooFewExamples(intent: "mergePdfs")])
    }

    func testNotJSON() {
        XCTAssertEqual(validator.validate(Data("not json".utf8)).issues, [.notJSON])
    }
}
