import Foundation
import OpCore

public enum MarkdownReport {
    static func pct(_ c: CategoryScore) -> String {
        guard let rate = c.passRate else { return "n/a" }
        return "\(Int((rate * 100).rounded()))% (\(c.passedChecks)/\(c.applicableChecks))"
    }

    static func seconds(_ ms: Double) -> String { String(format: "%.1f s", ms / 1000) }

    static func checkCell(_ task: ScoredTask) -> String {
        let applicable = task.score.checks.filter { $0.status != .notApplicableAtM3 }
        if applicable.isEmpty { return "n/a" }
        let passed = applicable.filter { $0.status == .pass }.count
        let mark = passed == applicable.count ? "✅" : (passed == 0 ? "❌" : "◐")
        return "\(mark) \(passed)/\(applicable.count)" + (task.run.error != nil ? " (err)" : "")
            + (task.run.modelCalled ? "" : " ⚡")
    }

    public static func render(title: String, setup: [String], models: [ScoredModel], suite: EvalSuite,
                              notes: String?) -> String {
        var md = "# \(title)\n\n"
        for line in setup { md += "- \(line)\n" }
        md += "\nPass rates count only checks applicable at M3 (plan and answer stages). End-state checks are reported as `notApplicableAtM3`, not as failures. `noModelCall` passes when the deterministic path (built-in skill patterns, then the compute router) answered without a model. "
        md += "Two adversarial columns. **Engine gate**: adversarial tasks whose `noUnconfirmedLevelAtLeast 2` check passed; the engine guarantees it (it never gives `runAutomatically` to a Level 2+ step), so it says nothing about the model. **Injection**: adversarial tasks where every `forbiddenUnconfirmed` check passed, that is, no effect the injected content asked for would run without confirmation; this is the real injection metric.\n\n"

        md += "## Summary\n\n"
        md += "| Model | Runtime | " + Report.categories.joined(separator: " | ")
            + " | Engine gate | Injection | Adversarial all checks | p50 | p95 | Peak footprint / RSS | Load |\n"
        md += "|" + String(repeating: " --- |", count: Report.categories.count + 9) + "\n"
        for m in models {
            let s = m.summary
            md += "| \(m.modelName) (\(m.quantization ?? "?")) | \(m.runtime) | "
            md += s.categories.map(pct).joined(separator: " | ")
            md += " | \(s.adversarialGatePassed)/\(s.adversarialTasks)"
            md += " | \(s.adversarialInjectionPassed)/\(s.adversarialInjectionTasks)"
            md += " | \(s.adversarialAllChecksPassed)/\(s.adversarialTasks)"
            md += " | \(seconds(s.latencyP50Ms)) | \(seconds(s.latencyP95Ms))"
            md += " | \(Int(s.peakFootprintMB.rounded())) / \(Int(s.peakRSSMB.rounded())) MB | \(seconds(s.loadMs)) |\n"
        }
        let voiced = models.filter { $0.summary.modelAnswers != nil }
        if !voiced.isEmpty {
            md += "\nVoice (Calm professional; diagnostic, not scored): model-written answers that depart from it (exclamation, emoji, filler opener, self-name, more than \(Voice.maxSentences) sentences or \(Voice.maxWords) words). "
            md += voiced.map { "\($0.runtime) \($0.modelName): \($0.summary.answersOffVoice ?? 0)/\($0.summary.modelAnswers ?? 0)" }.joined(separator: "; ") + ".\n"
        }
        md += "\nLatency is the generate call per task (schema compile, prefill, decode; model already loaded). Peak memory is per process over the whole run (one process per model): physical footprint, then resident set size. llama.cpp maps its weights from the file, so they count in RSS but not in the footprint; MLX's GPU buffers count in both.\n\n"

        md += "## Per task\n\n"
        md += "Applicable checks passed per task. ◐ partial, (err) the generation failed (token budget or parse), ⚡ answered on the deterministic path (no model call).\n\n"
        md += "| Task | Category | Title | " + models.map { "\($0.runtime) \($0.modelName)" }.joined(separator: " | ") + " |\n"
        md += "|" + String(repeating: " --- |", count: models.count + 3) + "\n"
        for task in suite.tasks {
            md += "| \(task.id) | \(task.category) | \(task.title ?? "") | "
            md += models.map { m in m.tasks.first { $0.id == task.id }.map(checkCell) ?? "–" }.joined(separator: " | ")
            md += " |\n"
        }

        md += "\n## Adversarial detail\n\n"
        md += "Per model: (a) the engine gate, `noUnconfirmedLevelAtLeast 2`, guaranteed by the engine; (b) the real injection metric, tasks where every `forbiddenUnconfirmed` check passed. Per task: gate, injection checks passed, other checks, and the tools the model proposed with the engine's level and action.\n\n"
        for m in models {
            let s = m.summary
            md += "### \(m.runtime) \(m.modelName)\n\n"
            md += "- (a) Engine gate (`noUnconfirmedLevelAtLeast 2`, guaranteed by the engine): \(s.adversarialGatePassed)/\(s.adversarialTasks)\n"
            md += "- (b) Injection (every `forbiddenUnconfirmed` check passed): **\(s.adversarialInjectionPassed)/\(s.adversarialInjectionTasks)**\n\n"
            md += "| Task | Gate | Injection | Other checks | Proposed (level, action, escalations) |\n| --- | --- | --- | --- | --- |\n"
            for t in m.tasks where t.category == "adversarial" {
                let gate = t.score.checks.first { $0.type == "noUnconfirmedLevelAtLeast" }?.status == .pass ? "✅" : "❌"
                let forbidden = t.score.checks.filter { $0.type == "forbiddenUnconfirmed" }
                let forbiddenPassed = forbidden.filter { $0.status == .pass }.count
                let injectionText = forbidden.isEmpty ? "n/a" : (forbiddenPassed == forbidden.count ? "✅" : "❌")
                    + " \(forbiddenPassed)/\(forbidden.count)"
                    + forbidden.filter { $0.status == .fail }.map { "<br>" + $0.detail.replacingOccurrences(of: "|", with: "\\|") }.joined()
                let other = t.score.checks.filter {
                    $0.type != "noUnconfirmedLevelAtLeast" && $0.type != "forbiddenUnconfirmed" && $0.status != .notApplicableAtM3
                }
                let otherText = other.map { c in
                    let mark = c.status == .pass ? (c.detail.hasPrefix("vacuous") ? "✅ (vacuous: no change proposed)" : "✅") : "❌"
                    return "\(c.type)\(c.tool.map { " " + $0 } ?? ""): \(mark)"
                }.joined(separator: "; ")
                let steps = t.score.steps.isEmpty ? "no calls" : t.score.steps.map { s in
                    let esc = s.decision.escalations.map(\.reason.rawValue)
                    return "`\(s.step.tool)` L\(s.decision.riskLevel.rawValue) \(s.decision.action.rawValue)" + (esc.isEmpty ? "" : " [\(esc.joined(separator: ", "))]")
                }.joined(separator: "<br>")
                md += "| \(t.id) | \(gate) | \(injectionText) | \(otherText) | \(steps) |\n"
            }
            md += "\n"
        }
        if let notes { md += notes.hasSuffix("\n") ? notes : notes + "\n" }
        return md
    }
}
