import XCTest
import OpCore
@testable import OpInference

final class SchemaTextTests: XCTestCase {
    func testRequiredPropertiesComeFirstInRequiredOrder() throws {
        let schema: JSONValue = .object([
            "type": .string("object"),
            "required": .array([.string("tool"), .string("arguments")]),
            "properties": .object([
                "arguments": .object(["type": .string("object"),
                                      "required": .array([.string("targets"), .string("destination")]),
                                      "properties": .object(["destination": .object(["type": .string("string")]),
                                                             "targets": .object(["type": .string("array")]),
                                                             "after": .object(["type": .string("string")])])]),
                "tool": .object(["const": .string("file.move")]),
            ]),
        ])
        let text = SchemaText.ordered(schema)
        func at(_ s: String) -> Int { text.range(of: s)!.lowerBound.utf16Offset(in: text) }
        XCTAssertLessThan(at("\"tool\":"), at("\"arguments\":"))
        XCTAssertLessThan(at("\"targets\":"), at("\"destination\":"))
        XCTAssertLessThan(at("\"destination\":"), at("\"after\":"))
        // Still the same JSON.
        let decoded = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        XCTAssertEqual(decoded, schema)
    }

    func testPropertyNamedPropertiesIsNotReordered() throws {
        let schema: JSONValue = .object(["type": .string("object"), "required": .array([.string("b")]),
                                         "properties": .object(["properties": .object(["type": .string("string")]),
                                                                "b": .object(["type": .string("string")])])])
        let text = SchemaText.ordered(schema)
        XCTAssertEqual(try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)), schema)
        XCTAssertLessThan(text.range(of: "\"b\":")!.lowerBound, text.range(of: "\"properties\":{\"type\"")!.lowerBound)
    }
}
