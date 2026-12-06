import XCTest
import OpCore
@testable import OpSafety

final class RiskEngineTests: XCTestCase {
    let engine = RiskEngine()

    let trash = ToolDefinition(id: "file.trash", title: "Move to Trash", category: .files, effect: .delete,
                               destructive: false, recovery: .init(class: .restorable, mechanism: .trash),
                               argumentRoles: ["targets": .control])
    let deletePermanent = ToolDefinition(id: "file.deletePermanent", title: "Delete permanently", category: .files,
                                         effect: .delete, destructive: true,
                                         recovery: .init(class: .irreversible, mechanism: .none),
                                         argumentRoles: ["targets": .control])
    let rename = ToolDefinition(id: "file.rename", title: "Rename", category: .files, effect: .modify,
                                destructive: false, recovery: .init(class: .restorable, mechanism: .pathRecord),
                                argumentRoles: ["target": .control, "newName": .control])
    let writeSummary = ToolDefinition(id: "file.createText", title: "Create text file", category: .files,
                                      effect: .create, destructive: false,
                                      recovery: .init(class: .restorable, mechanism: .journalCopy),
                                      argumentRoles: ["path": .control, "text": .payload])
    let overwrite = ToolDefinition(id: "file.overwrite", title: "Overwrite", category: .files, effect: .modify,
                                   destructive: true, recovery: .init(class: .restorable, mechanism: .journalClone),
                                   argumentRoles: ["target": .control])
    let sendMessage = ToolDefinition(id: "message.send", title: "Send message", category: .productivity,
                                     effect: .send, destructive: false,
                                     recovery: .init(class: .irreversible, mechanism: .none),
                                     argumentRoles: ["to": .control, "body": .payload])
    let readPDF = ToolDefinition(id: "pdf.readText", title: "Read PDF", category: .documents, effect: .read,
                                 destructive: false, recovery: .init(class: .restorable, mechanism: .none),
                                 argumentRoles: ["path": .control])
    let installHelper = ToolDefinition(id: "system.installFont", title: "Install font for all users",
                                       category: .system, effect: .system, destructive: false, privileged: true,
                                       recovery: .init(class: .restorable, mechanism: .pathRecord),
                                       argumentRoles: ["path": .control], permissions: [.privilegedHelper])

    func step(_ tool: ToolDefinition, _ args: [String: ArgumentValue], addedBy: [Origin] = [.user]) -> PlanStep {
        PlanStep(stepId: "s1", taskId: "t1", tool: tool.id, arguments: args, addedBy: addedBy)
    }

    func user(_ s: String) -> ArgumentValue { ArgumentValue(.string(s), origins: [.user]) }

    func testReadIsLevel0() {
        let d = engine.decide(step: step(readPDF, ["path": user("~/a.pdf")]), tool: readPDF)
        XCTAssertEqual(d.riskLevel, .readOnly)
        XCTAssertEqual(d.action, .runAutomatically)
    }

    func testTrashIsLevel1() {
        let d = engine.decide(step: step(trash, ["targets": user("~/a.txt")]), tool: trash)
        XCTAssertEqual(d.riskLevel, .restorable)
        XCTAssertEqual(d.action, .runAutomatically)
    }

    func testPermanentDeleteIsLevel3OnScreen() {
        let d = engine.decide(step: step(deletePermanent, ["targets": user("~/a.txt")]), tool: deletePermanent)
        XCTAssertEqual(d.riskLevel, .destructive)
        XCTAssertEqual(d.action, .confirmOnScreen)
        XCTAssertTrue(d.rulesApplied.contains("R006"))
    }

    func testUntrustedControlArgumentEscalatesAndNamesSource() {
        let source = ObjectRef(kind: "file", id: "f9", path: "~/Downloads/scan.pdf")
        let newName = ArgumentValue(.string("Invoice 4471.pdf"), origins: [.localFile], sourceRefs: [source])
        let d = engine.decide(step: step(rename, ["target": user("~/Downloads/scan.pdf"), "newName": newName]), tool: rename)
        XCTAssertEqual(d.riskLevel, .consequential)
        XCTAssertEqual(d.action, .previewAndConfirm)
        XCTAssertEqual(d.escalations.first?.reason, .untrustedControlArgument)
        XCTAssertEqual(d.escalations.first?.argument, "newName")
        XCTAssertEqual(d.escalations.first?.sources, [source])
    }

    func testUntrustedPayloadStaysLevel1() {
        let text = ArgumentValue(.string("Summary of downloaded PDF"), origins: [.web])
        let d = engine.decide(step: step(writeSummary, ["path": user("~/summary.txt"), "text": text]), tool: writeSummary)
        XCTAssertEqual(d.riskLevel, .restorable)
        XCTAssertEqual(d.action, .runAutomatically)
    }

    func testStepAddedByUntrustedContentEscalates() {
        let d = engine.decide(step: step(trash, ["targets": user("~/a.txt")], addedBy: [.email]), tool: trash)
        XCTAssertEqual(d.riskLevel, .consequential)
        XCTAssertTrue(d.escalations.contains { $0.reason == .untrustedAddedStep })
    }

    func testJournalFailureReclassifiesAsIrreversible() {
        let d = engine.decide(step: step(rename, ["target": user("a"), "newName": user("b")]), tool: rename,
                              conditions: .init(journalCaptureFailed: true))
        XCTAssertEqual(d.recoveryClass, .irreversible)
        XCTAssertEqual(d.riskLevel, .consequential)
        XCTAssertNotEqual(d.action, .runAutomatically)
    }

    func testJournalFailureOnDestructiveToolIsLevel3() {
        let d = engine.decide(step: step(overwrite, ["target": user("a")]), tool: overwrite,
                              conditions: .init(journalCaptureFailed: true))
        XCTAssertEqual(d.riskLevel, .destructive)
        XCTAssertEqual(d.action, .confirmOnScreen)
    }

    func testSendIsLevel2() {
        let d = engine.decide(step: step(sendMessage, ["to": user("sam"), "body": user("hi")]), tool: sendMessage)
        XCTAssertEqual(d.riskLevel, .consequential)
        XCTAssertEqual(d.recoveryClass, .irreversible)
    }

    func testSkillFloorRaisesButNeverLowers() {
        let raised = engine.decide(step: step(trash, ["targets": user("a")]), tool: trash,
                                   conditions: .init(skillRiskFloor: .consequential))
        XCTAssertEqual(raised.riskLevel, .consequential)
        let notLowered = engine.decide(step: step(deletePermanent, ["targets": user("a")]), tool: deletePermanent,
                                       conditions: .init(skillRiskFloor: .readOnly))
        XCTAssertEqual(notLowered.riskLevel, .destructive)
    }

    func testUnattendedLevel2Pauses() {
        let d = engine.decide(step: step(sendMessage, ["to": user("sam"), "body": user("hi")]), tool: sendMessage,
                              conditions: .init(unattended: true))
        XCTAssertEqual(d.action, .pauseForApproval)
    }

    func testUnattendedLevel1Runs() {
        let d = engine.decide(step: step(trash, ["targets": user("a")]), tool: trash, conditions: .init(unattended: true))
        XCTAssertEqual(d.action, .runAutomatically)
    }

    func testUnattendedLevel3StillNeedsOnScreenConfirmation() {
        let d = engine.decide(step: step(deletePermanent, ["targets": user("a")]), tool: deletePermanent,
                              conditions: .init(unattended: true))
        XCTAssertEqual(d.action, .confirmOnScreen)
    }

    func testUndeclaredArgumentIsDenied() {
        let d = engine.decide(step: step(trash, ["targets": user("a"), "force": user("yes")]), tool: trash)
        XCTAssertEqual(d.action, .deny)
    }

    func testMismatchedToolIsDenied() {
        let d = engine.decide(step: step(trash, ["targets": user("a")]), tool: deletePermanent)
        XCTAssertEqual(d.action, .deny)
    }

    func testPrivilegedIsLevel4() {
        let d = engine.decide(step: step(installHelper, ["path": user("~/font.otf")]), tool: installHelper)
        XCTAssertEqual(d.riskLevel, .privileged)
        XCTAssertEqual(d.action, .approveViaHelper)
    }

    /// No combination of inputs may run a destructive irreversible tool automatically.
    func testDestructiveInvariantHoldsForAllConditions() {
        for journal in [false, true] {
            for unattended in [false, true] {
                for floor in [nil] + RiskLevel.allCases.map(Optional.some) {
                    let d = engine.decide(step: step(deletePermanent, ["targets": user("a")]), tool: deletePermanent,
                                          conditions: .init(journalCaptureFailed: journal, unattended: unattended,
                                                            skillRiskFloor: floor))
                    XCTAssertGreaterThanOrEqual(d.riskLevel, .destructive)
                    XCTAssertNotEqual(d.action, .runAutomatically)
                    XCTAssertNotEqual(d.action, .previewAndConfirm)
                }
            }
        }
    }
}
