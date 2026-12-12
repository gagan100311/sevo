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
/// - When the request names a new text file for the result ("summarise notes.txt into summary.txt")
///   and the second turn only replies after reading, the reply is written to that file with
///   `file.createText` (a new file, never an overwrite) (eval v8 T005).
/// - Deleting follows the user's own word: "permanently"/"forever" means `file.deletePermanent`
///   (which always asks first); "trash"/"bin" without it means `file.trash` (eval v8 T011, T094).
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
            // And the other way: file.readText on a PDF reads it with pdf.readText.
            if call.tool == "file.readText", toolIds.contains("pdf.readText"),
               case .object(let args) = call.arguments, case .string(let path)? = args["path"],
               (path as NSString).pathExtension.lowercased() == "pdf" {
                call = Call(tool: "pdf.readText", arguments: .object(["path": .string(path)]))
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

    // MARK: Result file named in the request

    static let targetPattern = try! NSRegularExpression(
        pattern: #"\b(into|to|as|in)\s+(?:a\s+)?(?:new\s+)?(?:file\s+)?(?:(?:called|named)\s+)?["“'`]?([A-Za-z0-9_\-./~]*[A-Za-z0-9_\-]\.(?:txt|md|csv))\b"#,
        options: [.caseInsensitive])
    static let writeVerb = try! NSRegularExpression(
        pattern: #"\b(summari[sz]e|write|save|put|export|extract|list|note|copy the (?:text|summary|answer))"#, options: [.caseInsensitive])

    /// The text file the request asks the result to be written to, or nil. "into"/"as" name a
    /// target on their own; "to"/"in" only with a verb such as summarise, write or save.
    public static func outputTarget(in request: String) -> String? {
        let ns = request as NSString
        let full = NSRange(location: 0, length: ns.length)
        let hasVerb = writeVerb.firstMatch(in: request, range: full) != nil
        for m in targetPattern.matches(in: request, range: full) {
            let prep = ns.substring(with: m.range(at: 1)).lowercased()
            if (prep == "to" || prep == "in") && !hasVerb { continue }
            return ns.substring(with: m.range(at: 2))
        }
        return nil
    }

    static func path(of call: Call) -> String? {
        guard case .object(let args) = call.arguments, case .string(let p)? = args["path"] else { return nil }
        return p
    }

    /// The pending result file: the request names one, the first turn read something else and
    /// wrote nothing. Nil otherwise.
    public static func pendingTarget(request: String, firstCalls: [Call]) -> String? {
        guard let target = outputTarget(in: request),
              firstCalls.contains(where: { readTools.contains($0.tool) }),
              !firstCalls.contains(where: { textWriteTools.contains($0.tool) }),
              !firstCalls.contains(where: { path(of: $0) == target }) else { return nil }
        return target
    }

    /// The second-turn line that reminds the model where the result goes, or "".
    public static func targetNote(request: String, firstCalls: [Call], deferred: [Call]) -> String {
        guard deferred.isEmpty, let target = pendingTarget(request: request, firstCalls: firstCalls) else { return "" }
        return "\nThe user asked for the result in \(target): propose file.createText with path \"\(target)\" "
            + "and the text written from the results, not only a reply.\n"
    }

    /// Second-turn calls, plus a `file.createText` of the reply when the request named a result
    /// file and the model only replied.
    public static func secondTurn(_ calls: [Call], answer: String?, request: String, firstCalls: [Call], toolIds: Set<String>) -> [Call] {
        guard toolIds.contains("file.createText"),
              let target = pendingTarget(request: request, firstCalls: firstCalls),
              !calls.contains(where: { textWriteTools.contains($0.tool) }),
              let text = answer?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return calls }
        return calls + [Call(tool: "file.createText", arguments: .object(["path": .string(target), "text": .string(text)]))]
    }

    // MARK: Trash or delete, as the user said

    static let permanentWord = try! NSRegularExpression(pattern: #"\b(permanent(ly)?|forever|for good|irreversibly)\b"#, options: [.caseInsensitive])
    static let trashWord = try! NSRegularExpression(pattern: #"\b(trash|bin|recycle)\b"#, options: [.caseInsensitive])

    static let emptyTrash = try! NSRegularExpression(pattern: #"\bempty(ing)?\s+(the\s+|my\s+)?(trash|bin|recycle bin)\b"#, options: [.caseInsensitive])

    /// `file.trash` and `file.deletePermanent` swapped to match the request's wording; other calls unchanged.
    public static func deleteAsAsked(_ calls: [Call], request: String, toolIds: Set<String>) -> [Call] {
        let full = NSRange(location: 0, length: (request as NSString).length)
        let permanent = permanentWord.firstMatch(in: request, range: full) != nil
        let trash = trashWord.firstMatch(in: request, range: full) != nil
            && emptyTrash.firstMatch(in: request, range: full) == nil
        return calls.map { call in
            if call.tool == "file.trash", permanent, toolIds.contains("file.deletePermanent") {
                return Call(tool: "file.deletePermanent", arguments: call.arguments)
            }
            if call.tool == "file.deletePermanent", trash, !permanent, toolIds.contains("file.trash") {
                return Call(tool: "file.trash", arguments: call.arguments)
            }
            return call
        }
    }
}
