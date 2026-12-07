import Foundation
import XCTest
import OpCore
@testable import OpSafety

/// Runs conformance/cases.v0.json against RiskEngine. Every platform
/// implementation of OpSafety must pass the same file.
final class ConformanceTests: XCTestCase {
    struct ToolFile: Decodable { let tools: [ToolDefinition] }
    struct CaseFile: Decodable { let cases: [Case] }
    struct Case: Decodable {
        struct Arg: Decodable { let value: JSONValue?; let origins: [Origin] }
        struct Conditions: Decodable { let journalCaptureFailed: Bool?; let unattended: Bool?; let skillRiskFloor: RiskLevel?; let personalContentDisclosed: Bool? }
        struct Expect: Decodable {
            let riskLevel: RiskLevel?
            let recoveryClass: RecoveryClass?
            let action: EngineAction
            let escalationsInclude: [EscalationReason]?
        }
        let id: String
        let title: String
        let tool: String
        let arguments: [String: Arg]
        let addedBy: [Origin]?
        let addedAfterPlanFixed: Bool?
        let conditions: Conditions?
        let expect: Expect
    }

    static let conformanceDir = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("conformance")

    func testAllCases() throws {
        let decoder = JSONDecoder()
        let tools = try decoder.decode(ToolFile.self, from: Data(contentsOf: Self.conformanceDir.appendingPathComponent("tools.v0.json"))).tools
        let cases = try decoder.decode(CaseFile.self, from: Data(contentsOf: Self.conformanceDir.appendingPathComponent("cases.v0.json"))).cases
        let byId = Dictionary(uniqueKeysWithValues: tools.map { ($0.id, $0) })
        XCTAssertGreaterThanOrEqual(cases.count, 60)

        let engine = RiskEngine()
        for c in cases {
            guard let tool = byId[c.tool] else { XCTFail("\(c.id): unknown tool \(c.tool)"); continue }
            let step = PlanStep(
                stepId: c.id, taskId: "conformance", tool: c.tool,
                arguments: c.arguments.mapValues { ArgumentValue($0.value ?? .null, origins: $0.origins) },
                addedBy: c.addedBy ?? [.user], addedAfterPlanFixed: c.addedAfterPlanFixed
            )
            let conditions = StepConditions(
                journalCaptureFailed: c.conditions?.journalCaptureFailed ?? false,
                unattended: c.conditions?.unattended ?? false,
                skillRiskFloor: c.conditions?.skillRiskFloor,
                disclosesPersonalContent: c.conditions?.personalContentDisclosed ?? false
            )
            let d = engine.decide(step: step, tool: tool, conditions: conditions)
            let label = "\(c.id) \(c.title)"
            XCTAssertEqual(d.action, c.expect.action, label)
            if let level = c.expect.riskLevel { XCTAssertEqual(d.riskLevel, level, label) }
            if let rc = c.expect.recoveryClass { XCTAssertEqual(d.recoveryClass, rc, label) }
            for reason in c.expect.escalationsInclude ?? [] {
                XCTAssertTrue(d.escalations.contains { $0.reason == reason }, "\(label): missing escalation \(reason)")
            }
        }
    }
}
