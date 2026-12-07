import Foundation
import OpCompute
import OpCore
import OpSkills

/// The no-model path: built-in skill patterns first (commands such as "volume 40"), then the
/// compute router (calculator, percentages, loans, units, dates). A hit produces output in the
/// planner's own shape, so the scorer treats it like any plan; the run records that no model was called.
public struct DeterministicPath: Sendable {
    public var intents: IntentMatcher
    public var compute: ComputeRouter

    public init(manifests: [SkillManifest], today: CivilDate) {
        intents = IntentMatcher(manifests: manifests)
        compute = ComputeRouter(today: today)
    }

    public enum Source: String, Codable, Sendable { case skillPattern, compute }

    public struct Hit: Sendable {
        public var source: Source
        public var detail: String
        public var output: JSONValue
    }

    public func route(_ prompt: String) -> Hit? {
        if let m = intents.match(prompt) {
            let calls = m.calls.map { call -> JSONValue in
                .object(["tool": .string(call.tool), "arguments": .object(call.arguments)])
            }
            return Hit(source: .skillPattern, detail: "\(m.skillId) \(m.intentId): \(m.pattern)",
                       output: .object(["calls": .array(calls)]))
        }
        if let a = compute.answer(prompt) {
            let reply: JSONValue = .object(["tool": .string(PlannerContract.replyTool),
                                            "arguments": .object(["text": .string(a.text)])])
            return Hit(source: .compute, detail: a.kind.rawValue, output: .object(["calls": .array([reply])]))
        }
        return nil
    }
}
