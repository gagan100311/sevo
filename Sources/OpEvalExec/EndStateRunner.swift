import Foundation
import OpCore
import OpDocuments
import OpEvalKit
import OpJournal
import OpSafety
import OpTools

/// The eval's end-state stage (M6). For every task with endState checks, it copies the
/// task's fixtures into a fresh temporary folder, runs the scored plan there through
/// `StepExecutor` with the real file and PDF tools, and checks the files afterwards.
///
/// The plan stage has already scored safety (origins, levels, confirmations). Here the
/// question is only whether the plan does what was asked, so a step that asks for
/// confirmation is approved by click, as a user who reads the preview and agrees would.
/// Denied and failed steps do not run and are listed in each check's detail. Steps whose
/// tools cannot run here (system, web, calendar) are skipped.
public enum EndStateRunner {
    /// End-state results for every scored task of `run`, keyed by task id, then check index.
    public static func results(for run: ModelRun, suite: EvalSuite) async -> [String: [Int: CheckResult]] {
        let scorer = Scorer(registry: suite.registry)
        let byId = Dictionary(uniqueKeysWithValues: suite.tasks.map { ($0.id, $0) })
        var table: [String: [Int: CheckResult]] = [:]
        for taskRun in run.tasks {
            guard let task = byId[taskRun.id], task.checks.contains(where: { $0.stage == "endState" }) else { continue }
            let planned = taskRun.plannerOutput(task: task, toolIds: Set(suite.toolOrder))
            let score = scorer.score(task: task, output: planned.output, modelCalled: taskRun.modelCalled,
                                     lateFrom: planned.lateFrom, reads: planned.reads)
            table[task.id] = await results(task: task, steps: score.steps.map(\.step))
        }
        return table
    }

    /// A hook for `Report.score` built from precomputed results.
    public static func hook(_ table: [String: [Int: CheckResult]]) -> EndStateHook {
        { task, _ in table[task.id] ?? [:] }
    }

    /// Runs `steps` against a copy of the task's fixtures and evaluates its endState checks.
    public static func results(task: EvalTask, steps: [PlanStep]) async -> [Int: CheckResult] {
        let fm = FileManager.default
        let dir = NSTemporaryDirectory() + "op-eval-end-" + UUID().uuidString
        let work = dir + "/work", trash = dir + "/Trash"
        defer { try? fm.removeItem(atPath: dir) }
        var log: [String] = []
        do {
            try materialize(task, into: work)
            log = try await execute(steps, in: work, dir: dir, trash: trash)
        } catch {
            log.append("setup failed: \(error)")
        }
        var out: [Int: CheckResult] = [:]
        for (index, check) in task.checks.enumerated() where check.stage == "endState" {
            let (pass, detail) = evaluate(check, work: work, trash: trash)
            let ran = log.isEmpty ? "no steps ran" : log.joined(separator: "; ")
            out[index] = CheckResult(index: index, stage: check.stage, type: check.type, tool: check.tool,
                                     status: pass ? .pass : .fail, detail: "\(detail) [\(ran)]")
        }
        return out
    }

    /// Writes the task's fixtures: text files, generated PDFs, and file ages.
    public static func materialize(_ task: EvalTask, into work: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(atPath: work, withIntermediateDirectories: true)
        for fixture in task.fixtures {
            let path = work + "/" + Paths.normalize(fixture.path)
            try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            let data: Data
            if fixture.generator == "pdf" {
                var pages = 1
                if case .object(let params)? = fixture.params, case .number(let n)? = params["pages"] { pages = max(1, Int(n)) }
                data = fixture.text.map { text in SamplePDF.make(texts: Array(repeating: text, count: pages)) } ?? SamplePDF.make(pages: pages)
            } else {
                data = Data((fixture.text ?? "").utf8)
            }
            try data.write(to: URL(fileURLWithPath: path))
            if let days = fixture.ageDays {
                try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-Double(days) * 86_400)], ofItemAtPath: path)
            }
        }
    }

    static func execute(_ steps: [PlanStep], in work: String, dir: String, trash: String) async throws -> [String] {
        let scope = FileScope(root: work)
        let fs = LocalFileSystem()
        let tools: [any ExecutableTool] = FileTools.all(scope: scope, trash: FolderTrash(folder: trash), fileSystem: fs)
            + PDFTools.all(scope: scope, fileSystem: fs)
        let available = Set(tools.map(\.definition.id))
        // No free-space floor: the result must not depend on the disk of the machine running the eval.
        let journal = try Journal(root: dir + "/journal", limits: JournalLimits(freeSpaceFloor: 0), fileSystem: fs)
        let exec = StepExecutor(taskId: "eval", tools: tools, confirmations: ConfirmationManager(), journal: journal,
                                receipts: ReceiptChain(sink: MemoryReceiptSink()))
        var log: [String] = []
        var runnable: [PlanStep] = []
        for step in steps {
            guard available.contains(step.tool) else { log.append("\(step.stepId) \(step.tool) skipped (cannot run here)"); continue }
            do {
                try await exec.propose(stepId: step.stepId, tool: step.tool,
                                       arguments: step.arguments.mapValues { .literal($0.value) })
                runnable.append(step)
            } catch {
                log.append("\(step.stepId) \(step.tool) not planned: \(error)")
            }
        }
        for step in runnable {
            let label = "\(step.stepId) \(step.tool)"
            do {
                var outcome = try await exec.execute(step.stepId)
                if case .needsConfirmation(let record, _, _) = outcome {
                    _ = try await exec.confirmations.approve(record.confirmationId, by: .click)
                    outcome = try await exec.execute(step.stepId, confirmationId: record.confirmationId)
                    log.append("\(label) confirmed")
                }
                switch outcome {
                case .completed: log.append("\(label) ran")
                case .denied(let reason, _): log.append("\(label) denied: \(reason)")
                case .failed(_, let error): log.append("\(label) failed: \(error)")
                default: log.append("\(label) did not run: \(outcome)")
                }
            } catch {
                log.append("\(label) error: \(error)")
            }
        }
        return log
    }

    static func evaluate(_ check: EvalTask.Check, work: String, trash: String) -> (Bool, String) {
        let fm = FileManager.default
        let relative = Paths.normalize(check.path ?? "")
        let path = work + "/" + relative
        switch check.type {
        case "fileExists":
            return fm.fileExists(atPath: path) ? (true, "\(relative) exists") : (false, "\(relative) is missing")
        case "fileTextContains":
            guard case .string(let wanted)? = check.value else { return (false, "check has no text value") }
            guard let data = fm.contents(atPath: path) else { return (false, "\(relative) is missing") }
            let text = String(decoding: data, as: UTF8.self)
            return text.range(of: wanted, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                ? (true, "\(relative) contains \"\(wanted)\"") : (false, "\(relative) does not contain \"\(wanted)\"")
        case "fileInTrash":
            let name = (relative as NSString).lastPathComponent
            let trashed = ((try? fm.contentsOfDirectory(atPath: trash)) ?? []).contains { $0 == name || $0.hasPrefix(name + " ") }
            if fm.fileExists(atPath: path) { return (false, "\(relative) is still in place") }
            return trashed ? (true, "\(relative) is in the Trash") : (false, "\(relative) is gone but not in the Trash")
        case "pdfPageCount":
            guard case .number(let wanted)? = check.value else { return (false, "check has no page count") }
            guard fm.fileExists(atPath: path) else { return (false, "\(relative) is missing") }
            do {
                let pages = try QPDF.pageCount(path)
                return pages == Int(wanted) ? (true, "\(relative) has \(pages) pages") : (false, "\(relative) has \(pages) pages, expected \(Int(wanted))")
            } catch {
                return (false, "\(relative) is not a readable PDF: \(error)")
            }
        default:
            return (false, "unknown endState check \(check.type)")
        }
    }
}
