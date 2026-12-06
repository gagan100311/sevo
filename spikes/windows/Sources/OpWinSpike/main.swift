import Foundation
import OpCore
import OpSafety

let trash = ToolDefinition(id: "file.trash", title: "Move to Trash", category: .files, effect: .delete,
                           destructive: false, recovery: .init(class: .restorable, mechanism: .trash),
                           argumentRoles: ["targets": .control], editions: [.windows])
let deletePermanent = ToolDefinition(id: "file.deletePermanent", title: "Delete permanently", category: .files,
                                     effect: .delete, destructive: true,
                                     recovery: .init(class: .irreversible, mechanism: .none),
                                     argumentRoles: ["targets": .control], editions: [.windows])

let engine = RiskEngine()
let target = ArgumentValue(.string(#"C:\Users\Public\report.docx"#), origins: [.user])
let fromWeb = ArgumentValue(.string(#"C:\Users\Public\report.docx"#), origins: [.web])

let results: [(String, EngineDecision)] = [
    ("trash, user target", engine.decide(step: PlanStep(stepId: "1", taskId: "spike", tool: trash.id, arguments: ["targets": target]), tool: trash)),
    ("trash, web target", engine.decide(step: PlanStep(stepId: "2", taskId: "spike", tool: trash.id, arguments: ["targets": fromWeb]), tool: trash)),
    ("delete permanently", engine.decide(step: PlanStep(stepId: "3", taskId: "spike", tool: deletePermanent.id, arguments: ["targets": target]), tool: deletePermanent)),
]

let encoder = JSONEncoder()
encoder.outputFormatting = [.sortedKeys]
var ok = true
for (name, decision) in results {
    let json = String(decoding: try encoder.encode(decision), as: UTF8.self)
    print("\(name): \(json)")
}
ok = results[0].1.action == .runAutomatically
    && results[1].1.action == .previewAndConfirm
    && results[2].1.action == .confirmOnScreen
print(ok ? "SPIKE OK" : "SPIKE FAILED")
exit(ok ? 0 : 1)
