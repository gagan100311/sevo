import Foundation
import OpCore

public enum JSONSchemaGrammarError: Error, Equatable, CustomStringConvertible {
    case unsupported(String)

    public var description: String {
        switch self {
        case .unsupported(let what): "unsupported JSON Schema construct: \(what)"
        }
    }
}

/// Converts a JSON Schema subset to a GBNF grammar for llama.cpp's grammar sampler.
///
/// libllama does not export llama.cpp's own schema converter (it lives in `common`),
/// so this covers what tool-call schemas need: `type` (object, array, string, number,
/// integer, boolean, null, or a list of these), `properties`, `required`, `items`,
/// `enum`, `const`, `anyOf`/`oneOf`. Anything else that would constrain output is
/// rejected rather than silently ignored, so output never claims a constraint it lacks.
/// Object properties are emitted in a fixed order: required ones in `required` order,
/// then optional ones sorted by name.
public struct JSONSchemaGrammar {
    private var rules: [(String, String)] = []
    private var names: Set<String> = []

    public static func gbnf(for schema: JSONValue) throws -> String {
        var builder = JSONSchemaGrammar()
        let root = try builder.visit(schema, name: "root")
        if root != "root" { builder.add("root", root) }
        var lines = builder.rules.map { "\($0.0) ::= \($0.1)" }
        lines.append(contentsOf: primitives)
        return lines.joined(separator: "\n") + "\n"
    }

    static let primitives = [
        #"ws ::= [ \t\n]{0,2}"#,
        #"string ::= "\"" char* "\"""#,
        #"char ::= [^"\\\x7F\x00-\x1F] | "\\" (["\\/bfnrt] | "u" [0-9a-fA-F]{4})"#,
        #"number ::= "-"? ([0-9] | [1-9] [0-9]{0,15}) ("." [0-9]{1,16})? ([eE] [-+]? [0-9]{1,3})?"#,
        #"integer ::= "-"? ([0-9] | [1-9] [0-9]{0,15})"#,
        #"boolean ::= "true" | "false""#,
        #"null ::= "null""#,
        #"value ::= object | array | string | number | boolean | null"#,
        #"object ::= "{" ws ( string ":" ws value ( "," ws string ":" ws value )* )? "}""#,
        #"array ::= "[" ws ( value ( "," ws value )* )? "]""#,
    ]

    /// Keywords that only annotate, or that the grammar already implies.
    static let ignored: Set<String> = [
        "type", "properties", "required", "items", "enum", "const", "anyOf", "oneOf",
        "title", "description", "$schema", "$id", "examples", "default",
        "additionalProperties",
    ]

    private mutating func add(_ name: String, _ body: String) {
        rules.append((name, body))
        names.insert(name)
    }

    static let reserved: Set<String> = [
        "root", "ws", "string", "char", "number", "integer", "boolean", "null", "value",
        "object", "array",
    ]

    private mutating func fresh(_ base: String) -> String {
        let clean = String(base.map { $0.isLetter || $0.isNumber ? $0 : "-" })
        let stem = clean.isEmpty ? "r" : clean
        // "root" is allowed once, for the top-level rule.
        var name = stem
        var i = 1
        while names.contains(name) || (Self.reserved.contains(name) && name != "root") {
            name = "\(stem)-\(i)"
            i += 1
        }
        names.insert(name)
        return name
    }

    /// Returns a grammar expression (a rule name or an inline expression) for `schema`.
    private mutating func visit(_ schema: JSONValue, name: String) throws -> String {
        guard case .object(let s) = schema else {
            if schema == .bool(true) { return "value" }
            throw JSONSchemaGrammarError.unsupported("schema must be an object")
        }
        for key in s.keys where !Self.ignored.contains(key) {
            throw JSONSchemaGrammarError.unsupported(key)
        }
        if case .object(let extra)? = s["additionalProperties"], !extra.isEmpty {
            throw JSONSchemaGrammarError.unsupported("additionalProperties schema")
        }
        if let value = s["const"] { return Self.literal(try Self.encode(value)) }
        if case .array(let options)? = s["enum"] {
            guard !options.isEmpty else { throw JSONSchemaGrammarError.unsupported("empty enum") }
            return "(" + (try options.map { Self.literal(try Self.encode($0)) })
                .joined(separator: " | ") + ")"
        }
        if case .array(let options)? = s["anyOf"] ?? s["oneOf"] {
            let alternatives = try options.enumerated().map {
                try visit($0.element, name: "\(name)-\($0.offset)")
            }
            return "(" + alternatives.joined(separator: " | ") + ")"
        }
        switch s["type"] {
        case nil:
            return "value"
        case .array(let types)?:
            let alternatives = try types.map { t -> String in
                var copy = s
                copy["type"] = t
                return try visit(.object(copy), name: name)
            }
            return "(" + alternatives.joined(separator: " | ") + ")"
        case .string(let type)?:
            switch type {
            case "string", "number", "integer", "boolean", "null": return type
            case "array":
                guard let items = s["items"] else { return "array" }
                let item = try visit(items, name: "\(name)-item")
                let rule = fresh(name)
                add(rule, #""[" ws ( \#(item) ( "," ws \#(item) )* )? "]""#)
                return rule
            case "object":
                guard case .object(let properties)? = s["properties"], !properties.isEmpty else {
                    return "object"
                }
                return try objectRule(properties: properties, schema: s, name: name)
            default:
                throw JSONSchemaGrammarError.unsupported("type \(type)")
            }
        default:
            throw JSONSchemaGrammarError.unsupported("type value")
        }
    }

    private mutating func objectRule(
        properties: [String: JSONValue], schema s: [String: JSONValue], name: String
    ) throws -> String {
        var required: [String] = []
        if case .array(let list)? = s["required"] {
            for case .string(let key) in list where properties[key] != nil && !required.contains(key) {
                required.append(key)
            }
        }
        let optional = properties.keys.filter { !required.contains($0) }.sorted()
        let rule = fresh(name)
        func pair(_ key: String) throws -> String {
            let valueExpr = try visit(properties[key]!, name: "\(rule)-\(key)")
            return Self.literal(try Self.encode(.string(key))) + #" ":" ws "# + valueExpr
        }
        var body = #""{" ws"#
        let requiredPairs = try required.map { try pair($0) }
        let optionalPairs = try optional.map { try pair($0) }
        if !requiredPairs.isEmpty {
            body += " " + requiredPairs.joined(separator: #" "," ws "#)
            for p in optionalPairs { body += #" ( "," ws "# + p + " )?" }
        } else if !optionalPairs.isEmpty {
            // No required property: whichever optional property comes first has no
            // leading comma; every later one does.
            let alternatives = optionalPairs.indices.map { i in
                ([optionalPairs[i]] + optionalPairs[(i + 1)...].map { #"( "," ws "# + $0 + " )?" })
                    .joined(separator: " ")
            }
            body += " ( " + alternatives.joined(separator: " | ") + " )?"
        }
        body += #" ws "}""#
        add(rule, body)
        return rule
    }

    static func encode(_ value: JSONValue) throws -> String {
        switch value {
        case .null: return "null"
        case .bool(let b): return b ? "true" : "false"
        case .number(let n):
            return n == n.rounded() && abs(n) < 1e15 ? String(Int64(n)) : String(n)
        case .string(let str):
            var out = "\""
            for scalar in str.unicodeScalars {
                switch scalar {
                case "\"": out += "\\\""
                case "\\": out += "\\\\"
                case "\n": out += "\\n"
                case "\r": out += "\\r"
                case "\t": out += "\\t"
                case _ where scalar.value < 0x20: out += String(format: "\\u%04x", scalar.value)
                default: out.unicodeScalars.append(scalar)
                }
            }
            return out + "\""
        case .array, .object:
            throw JSONSchemaGrammarError.unsupported("non-scalar enum/const value")
        }
    }

    /// A GBNF string literal matching `text` exactly.
    static func literal(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }
}
