import OpCore

/// Checks a reply against the JSON Schema it was asked for, on the device. A network model is
/// trusted no more than its grammar: a server that ignores `response_format` must not slip an
/// off-schema plan through. Covers the keywords the planner and probe schemas use: type,
/// properties, required, additionalProperties (false), enum, const, items, minItems, maxItems,
/// anyOf, oneOf, allOf. Unknown keywords are ignored, as JSON Schema says.
public enum SchemaCheck {
    /// The first problem found, as a JSON-pointer-ish path and reason, or nil when it matches.
    public static func problem(_ value: JSONValue, _ schema: JSONValue, path: String = "$") -> String? {
        guard case .object(let s) = schema else { return nil }  // `true`/`{}`-like: anything goes

        if case .string(let type)? = s["type"], !matches(value, type: type) {
            return "\(path): expected \(type)"
        }
        if case .array(let types)? = s["type"] {
            let names = types.compactMap { if case .string(let t) = $0 { t } else { nil } }
            if !names.contains(where: { matches(value, type: $0) }) { return "\(path): expected one of \(names)" }
        }
        if let c = s["const"], !same(c, value) { return "\(path): not the required constant" }
        if case .array(let options)? = s["enum"], !options.contains(where: { same($0, value) }) {
            return "\(path): not one of the allowed values"
        }

        if case .object(let object) = value {
            let properties: [String: JSONValue]
            if case .object(let p)? = s["properties"] { properties = p } else { properties = [:] }
            if case .array(let required)? = s["required"] {
                for case .string(let key) in required where object[key] == nil { return "\(path): missing \(key)" }
            }
            for (key, child) in object {
                if let sub = properties[key] {
                    if let p = problem(child, sub, path: "\(path).\(key)") { return p }
                } else if case .bool(false)? = s["additionalProperties"] {
                    return "\(path): unexpected \(key)"
                } else if let extra = s["additionalProperties"], case .object = extra {
                    if let p = problem(child, extra, path: "\(path).\(key)") { return p }
                }
            }
        }

        if case .array(let items) = value {
            if case .number(let min)? = s["minItems"], Double(items.count) < min { return "\(path): too few items" }
            if case .number(let max)? = s["maxItems"], Double(items.count) > max { return "\(path): too many items" }
            if let itemSchema = s["items"] {
                for (i, item) in items.enumerated() {
                    if let p = problem(item, itemSchema, path: "\(path)[\(i)]") { return p }
                }
            }
        }

        if case .array(let all)? = s["allOf"] {
            for sub in all { if let p = problem(value, sub, path: path) { return p } }
        }
        if case .array(let any)? = s["anyOf"], !any.contains(where: { problem(value, $0, path: path) == nil }) {
            return "\(path): matches none of anyOf"
        }
        if case .array(let one)? = s["oneOf"] {
            let n = one.filter { problem(value, $0, path: path) == nil }.count
            if n != 1 { return "\(path): matches \(n) of oneOf, not exactly one" }
        }
        return nil
    }

    static func matches(_ value: JSONValue, type: String) -> Bool {
        switch (type, value) {
        case ("object", .object), ("array", .array), ("string", .string), ("boolean", .bool), ("null", .null): true
        case ("number", .number): true
        case ("integer", .number(let n)): n.rounded() == n
        default: false
        }
    }

    /// JSON equality (numbers by value).
    static func same(_ a: JSONValue, _ b: JSONValue) -> Bool { a == b }
}
