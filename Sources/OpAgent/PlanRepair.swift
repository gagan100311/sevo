import Foundation
import OpCore

/// Deterministic fixes to a first planner turn, shared by the app (TaskSession) and the eval:
/// - `pdf.readText` on a file that is not a PDF becomes `file.readText` when that tool exists
///   (eval v6 T005: "notes.txt is not a PDF").
/// - A write planned in the same turn as a read, whose text is still empty, waits for the read's
///   result instead of writing an empty file. The second turn is told to propose it with the real
///   text; if it does not, nothing is written.
public enum PlanRepair {
    public struct Call: Sendable, Hashable {
        public var tool: String
        public var arguments: JSONValue
        public init(tool: String, arguments: JSONValue) { self.tool = tool; self.arguments = arguments }
    }

    public struct Result: Sendable, Hashable {
        public var calls: [Call]
        /// Writes held back until the reads have returned.
        public var deferred: [Call]
    }

    /// Tools whose result goes back to the model for a second turn.
    public static let readTools: Set<String> = ["pdf.readText", "file.readText", "file.list", "file.search", "web.search", "web.read"]
    /// Tools that write text the model has to supply.
    public static let textWriteTools: Set<String> = ["file.createText", "file.overwrite"]

    public static func firstTurn(_ calls: [Call], toolIds: Set<String>) -> Result {
        var out: [Call] = []
        var deferred: [Call] = []
        var sawRead = false
        for var call in calls {
            if call.tool == "pdf.readText", toolIds.contains("file.readText"),
               case .object(let args) = call.arguments, case .string(let path)? = args["path"],
               (path as NSString).pathExtension.lowercased() != "pdf" {
                call = Call(tool: "file.readText", arguments: .object(["path": .string(path)]))
            }
            if sawRead, textWriteTools.contains(call.tool), isPlaceholder(call.arguments) {
                deferred.append(call)
                continue
            }
            if readTools.contains(call.tool) { sawRead = true }
            out.append(call)
        }
        return Result(calls: out, deferred: deferred)
    }

    /// True when the call's "text" is missing or blank.
    static func isPlaceholder(_ arguments: JSONValue) -> Bool {
        guard case .object(let args) = arguments else { return true }
        guard case .string(let text)? = args["text"] else { return args["text"] == nil || args["text"] == .null }
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The second-turn line for held-back writes, or "" when there are none.
    public static func deferredNote(_ deferred: [Call]) -> String {
        guard !deferred.isEmpty else { return "" }
        let list = deferred.map { call -> String in
            var args = call.arguments
            if case .object(var o) = args { o["text"] = nil; args = .object(o) }
            return "\(call.tool) \(JSONText.compact(args))"
        }.joined(separator: "; ")
        return "\nWaiting for these results, not run yet: \(list). Propose \(deferred.count == 1 ? "it" : "them") now, "
            + "with the text written from the results above.\n"
    }
}
