import OpCore
import XCTest

@testable import OpInferenceLlama

final class JSONSchemaGrammarTests: XCTestCase {
    func testToolCallSchema() throws {
        let schema: JSONValue = .object([
            "type": .string("object"),
            "required": .array([.string("tool"), .string("arguments")]),
            "properties": .object([
                "tool": .object([
                    "type": .string("string"),
                    "enum": .array([.string("pdf.merge"), .string("file.trash")]),
                ]),
                "arguments": .object(["type": .string("object")]),
            ]),
        ])
        let grammar = try JSONSchemaGrammar.gbnf(for: schema)
        XCTAssertTrue(
            grammar.hasPrefix(
                #"root ::= "{" ws "\"tool\"" ":" ws ("\"pdf.merge\"" | "\"file.trash\"") "," ws "\"arguments\"" ":" ws object ws "}""#
            ), grammar)
        XCTAssertTrue(grammar.contains("\nobject ::= "))
    }

    func testOptionalPropertiesAndArrays() throws {
        let schema: JSONValue = .object([
            "type": .string("object"),
            "properties": .object([
                "paths": .object(["type": .string("array"), "items": .object(["type": .string("string")])]),
                "count": .object(["type": .string("integer")]),
            ]),
        ])
        let grammar = try JSONSchemaGrammar.gbnf(for: schema)
        XCTAssertTrue(grammar.contains(#"root ::= "{" ws ( "\"count\"" ":" ws integer ( "," ws "\"paths\"" ":" ws root-paths )? | "\"paths\"" ":" ws root-paths )? ws "}""#), grammar)
        XCTAssertTrue(grammar.contains(#"root-paths ::= "[" ws ( string ( "," ws string )* )? "]""#), grammar)
    }

    func testRejectsUnsupportedConstraints() {
        let schema: JSONValue = .object(["type": .string("string"), "pattern": .string("^a")])
        XCTAssertThrowsError(try JSONSchemaGrammar.gbnf(for: schema)) { error in
            XCTAssertEqual(error as? JSONSchemaGrammarError, .unsupported("pattern"))
        }
    }

    func testLiteralEscaping() throws {
        XCTAssertEqual(try JSONSchemaGrammar.encode(.string("a\"b")), #""a\"b""#)
        XCTAssertEqual(JSONSchemaGrammar.literal(#""a\"b""#), #""\"a\\\"b\"""#)
    }
}
