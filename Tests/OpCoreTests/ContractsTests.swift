import Foundation
import XCTest
@testable import OpCore

final class ContractsTests: XCTestCase {
    func testOriginTrust() {
        XCTAssertTrue(Origin.user.isTrusted)
        XCTAssertTrue(Origin.system.isTrusted)
        for origin in Origin.allCases where origin != .user && origin != .system {
            XCTAssertFalse(origin.isTrusted, "\(origin) must be untrusted")
        }
    }

    func testMixedOriginsAreUntrusted() {
        XCTAssertTrue(ArgumentValue(.string("x"), origins: [.user, .web]).isUntrusted)
        XCTAssertFalse(ArgumentValue(.string("x"), origins: [.user]).isUntrusted)
    }

    func testDecodesToolContract() throws {
        let json = """
        {
          "contractVersion": "0", "id": "file.trash", "version": "0.1.0", "title": "Move to Trash",
          "category": "files", "effect": "delete", "destructive": false,
          "recovery": { "class": "restorable", "mechanism": "trash" },
          "input": { "type": "object", "required": ["targets"], "properties": { "targets": { "type": "array" } } },
          "argumentRoles": { "targets": "control" },
          "supportsDryRun": true, "editions": ["direct", "appStore", "windows"], "permissions": ["fileWrite"]
        }
        """
        let tool = try JSONDecoder().decode(ToolDefinition.self, from: Data(json.utf8))
        XCTAssertEqual(tool.id, "file.trash")
        XCTAssertEqual(tool.recovery.class, .restorable)
        XCTAssertEqual(tool.argumentRoles["targets"], .control)
        XCTAssertFalse(tool.isPrivileged)
    }

    func testRejectsUnknownRecoveryClass() {
        let json = #"{"class": "undoable", "mechanism": "trash"}"#
        XCTAssertThrowsError(try JSONDecoder().decode(ToolRecovery.self, from: Data(json.utf8)))
    }
}
