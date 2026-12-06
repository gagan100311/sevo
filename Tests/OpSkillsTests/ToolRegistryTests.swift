import Foundation
import XCTest
import OpCore
@testable import OpSkills

let repoRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

func loadJSON<T: Decodable>(_ type: T.Type, _ relativePath: String) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(contentsOf: repoRoot.appendingPathComponent(relativePath)))
}

final class ToolRegistryTests: XCTestCase {
    struct ToolFile: Decodable { let tools: [ToolDefinition] }

    func testConformanceFixturesRegister() throws {
        let tools = try loadJSON(ToolFile.self, "conformance/tools.v0.json").tools
        let registry = try ToolRegistry(tools)
        XCTAssertEqual(registry.tools.count, tools.count)
        XCTAssertEqual(registry.unresolvedCompensatingTools(), ["calendar.createEvent": "calendar.deleteEvent"])
    }

    func testExampleToolsRegister() throws {
        for name in ["tool-file-trash.json", "tool-file-delete-permanent.json", "tool-pdf-merge.json"] {
            let tool = try loadJSON(ToolDefinition.self, "contracts/examples/\(name)")
            XCTAssertEqual(ToolRegistry.check(tool), [], name)
        }
    }

    func testRejectsDuplicate() throws {
        let tool = try loadJSON(ToolDefinition.self, "contracts/examples/tool-file-trash.json")
        var registry = ToolRegistry()
        try registry.register(tool)
        XCTAssertThrowsError(try registry.register(tool)) { error in
            XCTAssertEqual((error as? ToolRegistrationError)?.issues, [.duplicate("file.trash")])
        }
    }

    func testRejectsRestorableWithoutCapture() {
        let tool = ToolDefinition(id: "file.overwrite", title: "Overwrite", category: .files, effect: .modify,
                                  destructive: true, recovery: .init(class: .restorable, mechanism: .none),
                                  argumentRoles: [:])
        XCTAssertEqual(ToolRegistry.check(tool), [.restorableNeedsCaptureMechanism(.none)])
    }

    func testRejectsArgumentRoleMismatch() {
        let input: JSONValue = .object(["type": .string("object"), "properties": .object(["a": .object([:]), "b": .object([:])])])
        let tool = ToolDefinition(id: "file.thing", title: "Thing", category: .files, effect: .create, destructive: false,
                                  recovery: .init(class: .restorable, mechanism: .journalCopy), input: input,
                                  argumentRoles: ["a": .control, "c": .payload])
        XCTAssertEqual(ToolRegistry.check(tool), [.argumentRolesMismatch(missing: ["b"], extra: ["c"])])
    }

    func testRejectsDestructiveRead() {
        let tool = ToolDefinition(id: "file.peek", title: "Peek", category: .files, effect: .read, destructive: true,
                                  recovery: .init(class: .restorable, mechanism: .none), argumentRoles: [:])
        XCTAssertEqual(ToolRegistry.check(tool), [.readToolCannotBeDestructive])
    }

    func testRejectsCompensatableWithoutTool() {
        let tool = ToolDefinition(id: "share.file", title: "Share", category: .files, effect: .send, destructive: false,
                                  recovery: .init(class: .compensatable, mechanism: .compensatingTool), argumentRoles: [:])
        XCTAssertEqual(ToolRegistry.check(tool), [.compensatableNeedsCompensatingTool])
    }

    func testRejectsPrivilegedWithoutHelper() {
        let tool = ToolDefinition(id: "system.root", title: "Root", category: .system, effect: .system, destructive: false,
                                  privileged: true, recovery: .init(class: .restorable, mechanism: .pathRecord),
                                  argumentRoles: [:])
        XCTAssertEqual(ToolRegistry.check(tool), [.privilegedNeedsHelperPermission])
    }

    func testRejectsMalformedIdAndVersion() {
        let tool = ToolDefinition(id: "Trash", version: "1.0", title: "T", category: .files, effect: .delete,
                                  destructive: false, recovery: .init(class: .restorable, mechanism: .trash),
                                  argumentRoles: [:])
        XCTAssertEqual(ToolRegistry.check(tool), [.malformedId("Trash"), .malformedVersion("1.0")])
    }

    func testSemanticVersionRanges() {
        XCTAssertEqual(SemanticVersion.satisfies("0.1.4", range: "^0.1.0"), true)
        XCTAssertEqual(SemanticVersion.satisfies("0.2.0", range: "^0.1.0"), false)
        XCTAssertEqual(SemanticVersion.satisfies("1.9.0", range: "^1.2.0"), true)
        XCTAssertEqual(SemanticVersion.satisfies("2.0.0", range: "^1.2.0"), false)
        XCTAssertEqual(SemanticVersion.satisfies("1.1.0", range: "^1.2.0"), false)
        XCTAssertEqual(SemanticVersion.satisfies("1.2.3", range: "1.2.3"), true)
        XCTAssertEqual(SemanticVersion.satisfies("1.2.3", range: "*"), true)
        XCTAssertNil(SemanticVersion.satisfies("1.2.3", range: ">=1"))
    }
}
