import Foundation
import OpCore
import XCTest
@testable import OpEvalKit

/// RESCORE=1 swift test --filter RescoreTests: rescores the latest recorded run with the current
/// heuristics and prints every check that changed (a regression check for scoring changes).
final class RescoreTests: XCTestCase {
    func testRescoreLatest() throws {
        guard let which = ProcessInfo.processInfo.environment["RESCORE"] else { return }
        let suite = OpEvalKitTests.suite
        // RESCORE=<path to a results .json> rescores that run; RESCORE=1 the v5 baseline.
        let url = which.hasSuffix(".json") ? URL(fileURLWithPath: which)
            : OpEvalKitTests.repo.appendingPathComponent("evals/results/m3-baseline-v5-2026-12-07.json")
        guard case .object(let root) = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: url)),
              case .array(let models)? = root["models"] else { return XCTFail() }
        let scorer = Scorer(registry: suite.registry)
        let byId = Dictionary(uniqueKeysWithValues: suite.tasks.map { ($0.id, $0) })
        for case .object(let m) in models {
            guard case .array(let tasks)? = m["tasks"] else { continue }
            var diffs: [String] = []
            var totals: [String: (Int, Int)] = [:]
            for case .object(let t) in tasks {
                guard case .string(let id)? = t["id"], let task = byId[id], let runV = t["run"],
                      case .object(let score)? = t["score"], case .array(let oldChecks)? = score["checks"] else { continue }
                let run = try JSONDecoder().decode(TaskRun.self, from: CanonicalJSON.data(runV))
                FollowUp.grounding = false
                let raw = run.plannerOutput(task: task, toolIds: Set(suite.toolOrder)).output.answer
                FollowUp.grounding = true
                let p = run.plannerOutput(task: task, toolIds: Set(suite.toolOrder))
                if raw != p.output.answer { diffs.append("\(id) grounding replaced: \(raw ?? "")") }
                let new = scorer.score(task: task, output: p.output, modelCalled: run.modelCalled, lateFrom: p.lateFrom, reads: p.reads)
                // End-state checks need the Mac's end-state stage; compare plan and answer checks only.
                let old = oldChecks.compactMap { c -> String? in
                    guard case .object(let o) = c, case .string(let s)? = o["status"], o["stage"] != .string("endState") else { return nil }
                    return s
                }
                let now = new.checks.filter { $0.stage != "endState" }.map(\.status.rawValue)
                if old != now { diffs.append("\(id): \(old) -> \(now)") }
                let counted = new.checks.filter { $0.stage != "endState" }
                let t = totals[task.category] ?? (0, 0)
                totals[task.category] = (t.0 + counted.filter { $0.status == .pass }.count, t.1 + counted.count)
            }
            print("TOTALS \(m["key"].map { JSONText.compact($0) } ?? "?") (plan and answer checks): "
                  + totals.keys.sorted().map { "\($0) \(totals[$0]!.0)/\(totals[$0]!.1)" }.joined(separator: ", "))
            print("MODEL \(m["key"].map { JSONText.compact($0) } ?? "?"): \(diffs.count) changed\n  " + diffs.joined(separator: "\n  "))
        }
    }
}
