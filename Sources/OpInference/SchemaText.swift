import Foundation
import OpCore

/// Serialises a JSON Schema for a grammar compiler that follows the order of `properties` as
/// written (xgrammar, used by the MLX provider). Each object's properties come in `required`
/// order first, then the rest sorted, so the model writes `"tool"` before `"arguments"` and a
/// file's targets before its destination, as the llama.cpp grammar already does. Every other
/// object's keys are sorted, so the text is stable.
public enum SchemaText {
    public static func ordered(_ schema: JSONValue) -> String {
        text(schema, propertyOrder: nil)
    }

    static func text(_ value: JSONValue, propertyOrder: [String]?) -> String {
        switch value {
        case .object(let object):
            var keys = object.keys.sorted()
            if let first = propertyOrder?.filter({ object[$0] != nil }), !first.isEmpty {
                keys = first + keys.filter { !first.contains($0) }
            }
            var required: [String] = []
            if case .array(let list)? = object["required"] {
                for case .string(let key) in list where !required.contains(key) { required.append(key) }
            }
            let members = keys.map { key -> String in
                // Only the map under "properties" takes the required order; its values are schemas.
                let order: [String]? = key == "properties" && propertyOrder == nil ? required : nil
                return scalar(.string(key)) + ":" + text(object[key]!, propertyOrder: order)
            }
            return "{" + members.joined(separator: ",") + "}"
        case .array(let list):
            return "[" + list.map { text($0, propertyOrder: nil) }.joined(separator: ",") + "]"
        default:
            return scalar(value)
        }
    }

    static func scalar(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard let data = try? encoder.encode(value) else { return "null" }
        return String(decoding: data, as: UTF8.self)
    }
}
