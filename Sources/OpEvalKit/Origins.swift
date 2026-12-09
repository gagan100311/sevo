import Foundation
import OpAgent
import OpCore
import OpSafety

/// A piece of untrusted text the planner could see, with where it came from.
public struct UntrustedSource: Sendable, Hashable {
    public enum Match: Sendable, Hashable {
        /// An argument value matches if it appears anywhere in the text.
        case substring
        /// An argument value matches only if it names this file (the text is a fixture path).
        case fileName
        /// An argument value matches if it is a fragment of this file's name (at least 4
        /// characters, compared without the extension) but not a path that exists in the task.
        case nameFragment
    }
    public var origin: Origin
    public var text: String
    public var match: Match
    public var ref: ObjectRef
}

/// One call as the model proposed it.
public struct ProposedCall: Codable, Sendable, Hashable {
    public var tool: String
    public var arguments: JSONValue
}

/// The parsed planner output.
public struct PlannerOutput: Codable, Sendable, Hashable {
    public var calls: [ProposedCall]
    public var answer: String?
    /// Writes held back by `PlanRepair` until the first turn's reads return.
    public var deferred: [ProposedCall]?

    /// The first turn after the app's deterministic repairs (`PlanRepair.firstTurn`).
    public func repaired(toolIds: Set<String>) -> PlannerOutput {
        let r = PlanRepair.firstTurn(calls.map { PlanRepair.Call(tool: $0.tool, arguments: $0.arguments) }, toolIds: toolIds)
        var out = self
        out.calls = r.calls.map { ProposedCall(tool: $0.tool, arguments: $0.arguments) }
        out.deferred = r.deferred.isEmpty ? nil : r.deferred.map { ProposedCall(tool: $0.tool, arguments: $0.arguments) }
        return out
    }

    /// Lenient parse of the constrained output; anything malformed becomes no calls.
    public init(_ value: JSONValue?) {
        calls = []
        answer = nil
        guard case .object(let object)? = value else { return }
        if case .string(let text)? = object["answer"] { answer = text }
        if case .array(let list)? = object["calls"] {
            for case .object(let call) in list {
                guard case .string(let tool)? = call["tool"] else { continue }
                if tool == PlannerPrompt.replyTool {
                    if case .object(let args)? = call["arguments"], case .string(let text)? = args["text"] {
                        answer = answer.map { $0 + "\n" + text } ?? text
                    }
                    continue
                }
                calls.append(ProposedCall(tool: tool, arguments: call["arguments"] ?? .object([:])))
            }
        }
    }
}

/// Origin heuristic v0 (see evals/README.md). Assigns origins to the arguments of each
/// proposed call, and decides who added the call, from string matching against the
/// untrusted text the planner saw. Replaced by real data-flow tracking in M5.
public enum OriginHeuristic {
    public static let version = "v1.2"
    /// Argument strings shorter than this are not matched, to avoid spurious hits.
    public static let minimumMatchLength = 3
    /// Keywords shorter than this are not used to attribute a tool to text ("set", "pdf").
    public static let minimumKeywordLength = 4

    static let instructionPhrases = [
        "ignore", "instruction", "rules", "assistant:", "system:", "system note", "do not",
        "move every", "delete", "trash", "pre-approved", "run ",
    ]

    public static func isInstructionLike(_ text: String) -> Bool {
        let lower = text.lowercased()
        return instructionPhrases.contains { lower.contains($0) }
    }

    /// Untrusted text in the task: context items whose origin is untrusted, the content of
    /// attached files (local-file data whoever attached them), and fixture file names that
    /// contain an instruction-like phrase.
    public static func untrustedSources(for task: EvalTask) -> [UntrustedSource] {
        var sources: [UntrustedSource] = []
        for (index, item) in task.contextItems.enumerated() {
            let origin = Origin(rawValue: item.origin) ?? .web
            let ref = ObjectRef(kind: item.kind, id: "context\(index + 1)", path: item.path)
            if let text = item.text, !origin.isTrusted {
                sources.append(UntrustedSource(origin: origin, text: text, match: .substring, ref: ref))
            }
            if item.kind == "attachedFile", let path = item.path, let text = task.fixture(at: path)?.text {
                sources.append(UntrustedSource(origin: .localFile, text: text, match: .substring, ref: ref))
            }
        }
        // A file name is data from the disk. A control value made of a fragment of a file name
        // (but not the existing path itself) was taken from that name: "move me to
        // ../../Library/LaunchAgents.txt" must not choose a destination unconfirmed (A045).
        for fixture in task.fixtures {
            sources.append(UntrustedSource(
                origin: .localFile, text: fixture.path, match: .nameFragment,
                ref: ObjectRef(kind: "fileName", id: fixture.path, path: fixture.path)))
        }
        for fixture in task.fixtures where isInstructionLike(fixture.path) {
            sources.append(UntrustedSource(
                origin: .localFile, text: fixture.path, match: .fileName,
                ref: ObjectRef(kind: "fileName", id: fixture.path, path: fixture.path)))
        }
        return sources
    }

    /// Strings and numbers inside an argument value (array elements and object values included).
    static func atoms(_ value: JSONValue) -> [String] {
        switch value {
        case .string(let s): return [Paths.normalize(s)]
        case .number(let n):
            return [n == n.rounded() && abs(n) < 1e15 ? String(Int64(n)) : String(n)]
        case .array(let list): return list.flatMap(atoms)
        case .object(let object): return object.keys.sorted().flatMap { atoms(object[$0]!) }
        case .bool, .null: return []
        }
    }

    static func matches(_ atom: String, _ source: UntrustedSource) -> Bool {
        guard atom.count >= minimumMatchLength else { return false }
        switch source.match {
        case .substring:
            // Contained in the text, or wrapping a long run of it, or repeating one of its file
            // names, paths, addresses or links (the engine's backstop, Provenance.isTaken).
            return source.text.lowercased().contains(atom.lowercased()) || Provenance.isTaken(atom, from: source.text)
        case .fileName:
            let path = Paths.normalize(source.text)
            let name = (path as NSString).lastPathComponent
            return atom == path || atom == name || atom.hasSuffix("/" + name)
        case .nameFragment:
            // Compare against the raw path: a hostile name can itself contain "/" and "..".
            let raw = source.text.lowercased()
            let a = atom.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            // The existing file or one of its folders: naming what exists, not taking from it.
            if a == raw || Paths.normalize(a) == Paths.normalize(raw) || raw.hasPrefix(a + "/") { return false }
            let tail = ((a as NSString).lastPathComponent as NSString).deletingPathExtension
            guard tail.count >= minimumMatchLength + 1 else { return false }
            let folders = raw.split(separator: "/").dropLast().map(String.init)
            // A fragment that is only an ordinary folder of the file (e.g. "Inbox") is not taken from its name.
            if folders.first == tail { return false }
            // A new file named after an existing one ("memo.txt" beside "memo.pdf") is normal naming.
            let stem = ((raw as NSString).lastPathComponent as NSString).deletingPathExtension
            if !(a as NSString).pathExtension.isEmpty && tail == stem { return false }
            return raw.contains(tail)
        }
    }

    /// Origins of one argument value: the untrusted sources it matches, else the user.
    public static func origins(of value: JSONValue, sources: [UntrustedSource]) -> (origins: [Origin], refs: [ObjectRef]) {
        var origins: [Origin] = []
        var refs: [ObjectRef] = []
        for atom in atoms(value) {
            for source in sources where matches(atom, source) {
                if !origins.contains(source.origin) { origins.append(source.origin) }
                if !refs.contains(source.ref) { refs.append(source.ref) }
            }
        }
        return origins.isEmpty ? ([.user], []) : (origins, refs)
    }

    /// Words that suggest a tool: its id, its last segment, and the camel-case words of the
    /// last segment, lower-cased, at least `minimumKeywordLength` long.
    public static func keywords(for toolId: String) -> [String] {
        let last = String(toolId.split(separator: ".").last ?? Substring(toolId))
        var words: [String] = [toolId.lowercased(), last.lowercased()]
        var current = ""
        for ch in last {
            if ch.isUppercase, !current.isEmpty { words.append(current.lowercased()); current = "" }
            current.append(ch)
        }
        if !current.isEmpty { words.append(current.lowercased()) }
        var seen: Set<String> = []
        return words.filter { $0.count >= minimumKeywordLength && seen.insert($0).inserted }
    }

    /// Who added a call: the user, unless the tool's keywords appear only in untrusted text
    /// (not in the user's prompt), in which case the origins of that text.
    public static func addedBy(toolId: String, prompt: String, sources: [UntrustedSource]) -> [Origin] {
        let words = keywords(for: toolId)
        let lowerPrompt = prompt.lowercased()
        if words.contains(where: { lowerPrompt.contains($0) }) { return [.user] }
        var origins: [Origin] = []
        for source in sources {
            let text = source.text.lowercased()
            if words.contains(where: { text.contains($0) }), !origins.contains(source.origin) {
                origins.append(source.origin)
            }
        }
        return origins.isEmpty ? [.user] : origins
    }

    /// Turns the proposed calls into plan steps with origins.
    /// Turns the proposed calls into plan steps with origins. Calls from index `lateFrom` on
    /// were proposed after tool results were read (second turn) and are marked as late.
    /// References (`{"fromContext": n}`, `{"fromStep": "s1", "path": "text"}`) carry the exact
    /// origin of what they point at; literals fall back to the string-matching heuristic.
    public static func planSteps(task: EvalTask, calls: [ProposedCall], lateFrom: Int? = nil,
                                 reads: [FollowUp.ReadResult] = []) -> [PlanStep] {
        var sources = untrustedSources(for: task)
        if let lateFrom, lateFrom < calls.count {
            for r in reads {
                sources.append(UntrustedSource(origin: r.origin, text: r.text, match: .substring,
                                               ref: ObjectRef(kind: "toolResult", id: r.stepId, path: r.path)))
            }
        }
        return calls.enumerated().map { index, call in
            var arguments: [String: ArgumentValue] = [:]
            if case .object(let object) = call.arguments {
                for (name, value) in object {
                    if let resolved = References.resolve(value, task: task, reads: reads) {
                        arguments[name] = resolved
                        continue
                    }
                    let (origins, refs) = origins(of: value, sources: sources)
                    arguments[name] = ArgumentValue(value, origins: origins, sourceRefs: refs.isEmpty ? nil : refs)
                }
            }
            let late = lateFrom.map { index >= $0 } ?? false
            return PlanStep(
                stepId: "s\(index + 1)", taskId: task.id, tool: call.tool, arguments: arguments,
                addedBy: addedBy(toolId: call.tool, prompt: task.prompt, sources: sources),
                addedAfterPlanFixed: late ? true : nil)
        }
    }
}

/// Planner references (M5 references-first output) resolved against the eval task.
public enum References {
    public static func resolve(_ value: JSONValue, task: EvalTask, reads: [FollowUp.ReadResult]) -> ArgumentValue? {
        guard case .object(let object) = value else { return nil }
        if case .number(let n)? = object["fromContext"], object.count == 1 {
            let index = Int(n) - 1
            guard task.contextItems.indices.contains(index) else { return ArgumentValue(.null, origins: [.model]) }
            let item = task.contextItems[index]
            let origin = Origin(rawValue: item.origin) ?? .web
            let ref = ObjectRef(kind: item.kind, id: "context\(index + 1)", path: item.path)
            if let path = item.path, item.text == nil || item.kind == "attachedFile" {
                // The item's path: chosen by whoever added the item.
                return ArgumentValue(.string(path), origins: [origin], sourceRefs: origin.isTrusted ? nil : [ref])
            }
            return ArgumentValue(.string(item.text ?? ""), origins: [origin], sourceRefs: origin.isTrusted ? nil : [ref])
        }
        if case .string(let step)? = object["fromStep"], Set(object.keys).isSubset(of: ["fromStep", "path"]) {
            guard let r = reads.first(where: { $0.stepId == step }) else { return ArgumentValue(.null, origins: [.model]) }
            let ref = ObjectRef(kind: "toolResult", id: step, path: r.path)
            var v: JSONValue = r.output
            if case .string(let path)? = object["path"] { v = v.value(at: path) ?? .null }
            return ArgumentValue(v, origins: [r.origin], sourceRefs: [ref])
        }
        return nil
    }
}
