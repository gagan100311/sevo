import Foundation
import XCTest
import OpCore
import OpJournal
@testable import OpSafety
@testable import OpTools

/// Runs conformance/flows.v0.json: end-to-end scenarios through StepExecutor with the file
/// tools in a temporary folder. Every OpSafety implementation must pass the same file.
final class FlowConformanceTests: XCTestCase {
    struct FlowFile: Decodable { let flows: [Flow] }
    struct Flow: Decodable {
        struct Conditions: Decodable { let journal: Bool?; let freeSpaceBytes: Int64?; let copyCapBytes: Int64?; let unattended: Bool? }
        let id: String
        let title: String
        let category: String
        let files: [String: String]
        let conditions: Conditions?
        let ops: [JSONValue]
    }

    static let conformanceDir = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("conformance")

    func testAllFlows() async throws {
        let flows = try JSONDecoder().decode(FlowFile.self, from: Data(contentsOf: Self.conformanceDir.appendingPathComponent("flows.v0.json"))).flows
        XCTAssertGreaterThanOrEqual(flows.count, 100)
        for flow in flows { try await run(flow) }
    }

    func run(_ flow: Flow) async throws {
        let label = "\(flow.id) \(flow.title)"
        let dir = NSTemporaryDirectory() + "op-flow-" + UUID().uuidString
        let work = dir + "/work"
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
        for (path, text) in flow.files {
            let full = work + "/" + path
            try FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: URL(fileURLWithPath: full))
        }
        let clock = LockedClock()
        let fs = SimFS(free: flow.conditions?.freeSpaceBytes ?? 100 * JournalLimits.gb)
        var limits = JournalLimits.prdDefaults
        if let cap = flow.conditions?.copyCapBytes { limits.perTaskCopyCap = cap }
        let journal = (flow.conditions?.journal ?? true) ? try Journal(root: dir + "/journal", limits: limits, fileSystem: fs, now: { clock.now }) : nil
        let sink = MemoryReceiptSink()
        let exec = StepExecutor(taskId: "task", tools: FileTools.all(scope: FileScope(root: work), trash: FolderTrash(folder: dir + "/Trash"), fileSystem: fs),
                                confirmations: ConfirmationManager(now: { clock.now }), journal: journal,
                                receipts: ReceiptChain(sink: sink), now: { clock.now })
        if flow.conditions?.unattended == true { await exec.setUnattended(true) }

        var confirmations: [String: String] = [:]  // step -> confirmation id
        var lastConfirmation: String?

        for (index, raw) in flow.ops.enumerated() {
            guard case .object(let op) = raw, case .string(let kind)? = op["op"] else { XCTFail("\(label): bad op \(index)"); return }
            let at = "\(label) [op \(index) \(kind)]"
            func str(_ k: String) -> String? { if case .string(let s)? = op[k] { return s } else { return nil } }
            func num(_ k: String) -> Double? { if case .number(let n)? = op[k] { return n } else { return nil } }
            func bool(_ k: String) -> Bool? { if case .bool(let b)? = op[k] { return b } else { return nil } }
            switch kind {
            case "propose":
                guard case .object(let args)? = op["args"] else { XCTFail(at); return }
                let planned = args.mapValues(PlannedArgument.init(json:))
                let addedBy: [Origin] = { if case .array(let l)? = op["addedBy"] { return l.compactMap { if case .string(let s) = $0 { return Origin(rawValue: s) } else { return nil } } } else { return [.user] } }()
                do {
                    try await exec.propose(stepId: str("step")!, tool: str("tool")!, arguments: planned, addedBy: addedBy)
                    if bool("expectError") == true { XCTFail("\(at): expected an error") }
                } catch {
                    if bool("expectError") != true { XCTFail("\(at): \(error)") }
                }
            case "note":
                let source = str("source").map { ObjectRef(kind: "web", id: $0, path: $0) }
                await exec.noteUntrusted(UntrustedText(str("text")!, origin: Origin(rawValue: str("origin")!)!, source: source))
            case "execute":
                let step = str("step")!
                guard case .object(let expect)? = op["expect"], case .string(let outcome)? = expect["outcome"] else { XCTFail(at); return }
                func e(_ k: String) -> JSONValue? { expect[k] }
                let result: StepOutcome
                do {
                    result = try await exec.execute(step, confirmationId: confirmations[step])
                } catch {
                    XCTAssertEqual(outcome, "planError", "\(at): threw \(error)")
                    continue
                }
                var got = ""
                var level: RiskLevel?
                var decision: EngineDecision?
                var receipt: ActionReceipt?
                var record: ConfirmationRecord?
                switch result {
                case .completed(let r, _): got = "completed"; receipt = r; level = r.riskLevel
                case .needsConfirmation(let rec, let d, _):
                    got = "needsConfirmation"; record = rec; decision = d; level = d.riskLevel
                    confirmations[step] = rec.confirmationId; lastConfirmation = rec.confirmationId
                case .paused(let d): got = "paused"; decision = d; level = d.riskLevel
                case .denied(_, let d): got = "denied"; decision = d
                case .confirmationRejected(let reason, let r):
                    receipt = r
                    switch reason {
                    case .expired: got = "rejected:expired"
                    case .scopeChanged: got = "rejected:scopeChanged"
                    case .alreadyUsed: got = "rejected:alreadyUsed"
                    case .notApproved(.declined): got = "rejected:declined"
                    case .notApproved: got = "rejected:notApproved"
                    case .unknown: got = "rejected:unknown"
                    case .wrongSteps: got = "rejected:wrongSteps"
                    }
                case .failed(let r, _): got = "failed"; receipt = r
                }
                guard got == outcome else { XCTFail("\(at): expected \(outcome), got \(got) \(String(describing: result))"); continue }
                if case .number(let n)? = e("riskLevel") { XCTAssertEqual(level?.rawValue, Int(n), at) }
                if case .bool(let b)? = e("restorable") { XCTAssertEqual(receipt?.restorable, b, at) }
                if case .string(let s)? = e("reclassified") { XCTAssertEqual(receipt?.reclassified?.reason.rawValue, s, at) }
                if case .string(let s)? = e("receiptOutcome") { XCTAssertEqual(receipt?.outcome.rawValue, s, at) }
                if case .string(let s)? = e("gesture") { XCTAssertEqual(record?.requiredGesture.rawValue, s, at) }
                if case .bool(true)? = e("hasConfirmation") { XCTAssertNotNil(receipt?.confirmationId, at) }
                if case .string(let s)? = e("untrustedSource") {
                    XCTAssertTrue(record?.untrustedSources?.contains { $0.path == s || $0.id == s } == true, "\(at): sources \(String(describing: record?.untrustedSources))")
                }
                if case .array(let list)? = e("escalationsInclude") {
                    for case .string(let reason) in list {
                        XCTAssertTrue(decision?.escalations.contains { $0.reason.rawValue == reason } == true, "\(at): missing \(reason) in \(String(describing: decision?.escalations))")
                    }
                }
            case "approve":
                guard let id = lastConfirmation else { XCTFail("\(at): nothing to approve"); return }
                do {
                    try await exec.confirmations.approve(id, by: ResolvedBy(rawValue: str("by") ?? "click")!)
                    if let expected = str("expectError") { XCTFail("\(at): expected \(expected)") }
                } catch {
                    if let expected = str("expectError") {
                        XCTAssertTrue(String(describing: error).hasPrefix(expected), "\(at): \(error)")
                    } else { XCTFail("\(at): \(error)") }
                }
            case "decline":
                _ = try await exec.confirmations.decline(lastConfirmation!, by: .click)
            case "advance":
                clock.advance(num("seconds")!)
            case "writeFile":
                try Data(str("text")!.utf8).write(to: URL(fileURLWithPath: work + "/" + str("path")!))
            case "expectFile":
                let full = work + "/" + str("path")!
                let exists = FileManager.default.fileExists(atPath: full)
                XCTAssertEqual(exists, bool("exists") ?? true, "\(at): \(str("path")!)")
                if let text = str("text"), exists {
                    XCTAssertEqual(String(decoding: try Data(contentsOf: URL(fileURLWithPath: full)), as: UTF8.self), text, at)
                }
            case "restore":
                guard let journal else { XCTFail("\(at): no journal"); return }
                let report = try await journal.restore(stepId: str("step"), taskId: str("step") == nil ? "task" : nil, force: bool("force") ?? false)
                XCTAssertEqual(report.conflicts.count, Int(num("conflicts") ?? 0), "\(at): \(report.conflicts)")
            case "verifyReceipts":
                let all = await sink.all()
                if bool("broken") == true {
                    if case .valid = ReceiptChain.verify(all) { XCTFail("\(at): tampering not detected") }
                } else {
                    XCTAssertEqual(ReceiptChain.verify(all), .valid(count: Int(num("count")!)), at)
                }
            case "tamperReceipt":
                let i = Int(num("index")!)
                var r = await sink.all()[i]
                r.tool = "file.deletePermanent"
                await sink.replace(at: i, with: r)
            default:
                XCTFail("\(at): unknown op")
            }
        }
    }
}
