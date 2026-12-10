import Foundation
import OpCore

/// Deterministic fixes to a first planner turn, shared by the app (TaskSession) and the eval:
/// - `pdf.readText` on a file that is not a PDF becomes `file.readText` when that tool exists
///   (eval v6 T005: "notes.txt is not a PDF").
/// - Arguments that say the same thing in a form the tool refuses are rewritten (any turn):
///   a rename's new name with the target's own folder in front ("Trip/trip-001.jpg" for
///   "Trip/IMG_3.jpg") becomes the bare name; a one-file copy whose destination repeats the
///   file's name ("Backup/notes.txt") goes to the folder ("Backup") (eval v7 T008, T096).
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
    public static let readTools: Set<String> = ["pdf.readText", "file.readText", "file.list", "file.search", "web.search", "web.read",
                                                "knowledge.search"]
    /// Tools that write text the model has to supply.
    public static let textWriteTools: Set<String> = ["file.createText", "file.overwrite"]

    public static func firstTurn(_ calls: [Call], toolIds: Set<String>) -> Result {
        var out: [Call] = []
        var deferred: [Call] = []
        var sawRead = false
        for var call in calls {
            call = normalized(call)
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

    /// Argument rewrites that keep the meaning, for calls of any turn.
    public static func normalized(_ call: Call) -> Call {
        guard case .object(var args) = call.arguments else { return call }
        func parent(_ p: String) -> String { (p as NSString).deletingLastPathComponent }
        func name(_ p: String) -> String { (p as NSString).lastPathComponent }
        switch call.tool {
        case "file.rename":
            if case .string(let target)? = args["target"], case .string(let newName)? = args["newName"],
               newName.contains("/"), !parent(newName).isEmpty, parent(newName) == parent(target) {
                args["newName"] = .string(name(newName))
            }
        case "file.copy", "file.move":
            if case .array(let targets)? = args["targets"], targets.count == 1, case .string(let target)? = targets.first,
               case .string(let destination)? = args["destination"], !parent(destination).isEmpty,
               name(destination) == name(target), parent(destination) != parent(target) {
                args["destination"] = .string(parent(destination))
            }
        default:
            return call
        }
        return Call(tool: call.tool, arguments: .object(args))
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
