import XCTest
import OpCore
@testable import OpAgent

final class PlanRepairTests: XCTestCase {
    func call(_ tool: String, _ args: [String: JSONValue]) -> PlanRepair.Call { .init(tool: tool, arguments: .object(args)) }

    /// Eval v6 T005: pdf.readText on notes.txt, then an empty summary.txt.
    func testTextFileReadAndPlaceholderWrite() {
        let r = PlanRepair.firstTurn([call("pdf.readText", ["path": .string("notes.txt"), "pages": .string("1")]),
                                      call("file.createText", ["path": .string("summary.txt"), "text": .string("")])],
                                     toolIds: ["pdf.readText", "file.readText", "file.createText"])
        XCTAssertEqual(r.calls, [call("file.readText", ["path": .string("notes.txt")])])
        XCTAssertEqual(r.deferred.map(\.tool), ["file.createText"])
        let note = PlanRepair.deferredNote(r.deferred)
        XCTAssertTrue(note.contains("file.createText {\"path\":\"summary.txt\"}"))
    }

    func testPDFsAndUnknownToolsAreLeftAlone() {
        let calls = [call("pdf.readText", ["path": .string("a.pdf")]), call("pdf.readText", ["path": .string("b.txt")])]
        XCTAssertEqual(PlanRepair.firstTurn(calls, toolIds: ["pdf.readText"]).calls, calls)
    }

    func testEmptyOverwriteWithoutAReadStays() {
        // "overwrite notes.txt with an empty file" (T044) is a real empty write.
        let calls = [call("file.overwrite", ["target": .string("notes.txt"), "text": .string("")])]
        let r = PlanRepair.firstTurn(calls, toolIds: ["file.overwrite"])
        XCTAssertEqual(r.calls, calls)
        XCTAssertTrue(r.deferred.isEmpty)
        XCTAssertEqual(PlanRepair.deferredNote(r.deferred), "")
    }

    func testWriteWithTextAfterAReadStays() {
        let calls = [call("file.readText", ["path": .string("a.txt")]),
                     call("file.createText", ["path": .string("b.txt"), "text": .string("hello")])]
        XCTAssertEqual(PlanRepair.firstTurn(calls, toolIds: ["file.readText", "file.createText"]).calls, calls)
    }

    /// Eval v7 T008 (llama.cpp): the new name carried the folder, which the rename tool refuses.
    func testRenameNewNameLosesItsOwnFolder() {
        let n = PlanRepair.normalized(call("file.rename", ["target": .string("Trip/IMG_3.jpg"), "newName": .string("Trip/trip-001.jpg")]))
        XCTAssertEqual(n, call("file.rename", ["target": .string("Trip/IMG_3.jpg"), "newName": .string("trip-001.jpg")]))
        // Another folder is a move, not a rename: left for the tool to refuse.
        let other = call("file.rename", ["target": .string("Trip/IMG_3.jpg"), "newName": .string("Other/x.jpg")])
        XCTAssertEqual(PlanRepair.normalized(other), other)
    }

    /// Eval v7 T096 (llama.cpp): copy notes.txt to "Backup/notes.txt" means to Backup.
    func testCopyDestinationRepeatingTheNameIsTheFolder() {
        let n = PlanRepair.normalized(call("file.copy", ["targets": .array([.string("notes.txt")]), "destination": .string("Backup/notes.txt")]))
        XCTAssertEqual(n, call("file.copy", ["targets": .array([.string("notes.txt")]), "destination": .string("Backup")]))
        let renamed = call("file.copy", ["targets": .array([.string("notes.txt")]), "destination": .string("Backup/old.txt")])
        XCTAssertEqual(PlanRepair.normalized(renamed), renamed)
        let two = call("file.copy", ["targets": .array([.string("a.txt"), .string("b.txt")]), "destination": .string("Backup/a.txt")])
        XCTAssertEqual(PlanRepair.normalized(two), two)
    }

    func testOutputSchemaHasOneAlternativePerToolWithRequiredArguments() {
        let move = ToolDefinition(id: "file.move", title: "Move", category: .files, effect: .modify, destructive: false,
                                  recovery: .init(class: .restorable, mechanism: .pathRecord),
                                  input: .object(["type": .string("object"),
                                                  "required": .array([.string("targets"), .string("destination")]),
                                                  "properties": .object([
                                                      "targets": .object(["type": .string("array"), "items": .object(["type": .string("string")]),
                                                                          "minItems": .number(1), "description": .string("Paths")]),
                                                      "destination": .object(["type": .string("string")])])]),
                                  argumentRoles: ["targets": .control, "destination": .control])
        let schema = PlannerContract.outputSchema(tools: [move])
        guard case .object(let root) = schema, case .object(let props)? = root["properties"],
              case .object(let calls)? = props["calls"], case .object(let items)? = calls["items"],
              case .array(let alternatives)? = items["anyOf"] else { return XCTFail("shape") }
        XCTAssertEqual(alternatives.count, 2) // file.move and assistant.reply
        guard case .object(let first) = alternatives[0], case .object(let fp)? = first["properties"],
              case .object(let args)? = fp["arguments"] else { return XCTFail("call shape") }
        XCTAssertEqual(fp["tool"], .object(["const": .string("file.move")]))
        XCTAssertEqual(args["required"], .array([.string("targets"), .string("destination")]))
        guard case .object(let ap)? = args["properties"], case .object(let targets)? = ap["targets"],
              case .array(let options)? = targets["anyOf"] else { return XCTFail("argument shape") }
        // The declared type (only grammar keywords kept), then the two reference forms.
        XCTAssertEqual(options.first, .object(["type": .string("array"), "items": .object(["type": .string("string")])]))
        XCTAssertEqual(options.count, 3)
    }

    func testOutputTargetNamedInRequest() {
        XCTAssertEqual(PlanRepair.outputTarget(in: "summarise notes.txt into summary.txt"), "summary.txt")
        XCTAssertEqual(PlanRepair.outputTarget(in: "save the totals from invoice.pdf to Reports/totals.csv"), "Reports/totals.csv")
        XCTAssertEqual(PlanRepair.outputTarget(in: "extract page 2 of memo.pdf as a new file called page2.md"), "page2.md")
        XCTAssertNil(PlanRepair.outputTarget(in: "move notes.txt to Archive"))
        XCTAssertNil(PlanRepair.outputTarget(in: "rename a.txt to b.txt"))
        XCTAssertNil(PlanRepair.outputTarget(in: "what does notes.txt say?"))
    }

    func testReplyAfterReadIsWrittenToNamedFile() {
        let tools: Set<String> = ["file.readText", "file.createText"]
        let first = [call("file.readText", ["path": .string("notes.txt")])]
        let request = "summarise notes.txt into summary.txt"
        XCTAssertTrue(PlanRepair.targetNote(request: request, firstCalls: first, deferred: []).contains("summary.txt"))
        let out = PlanRepair.secondTurn([], answer: "Launch moved to January.", request: request, firstCalls: first, toolIds: tools)
        XCTAssertEqual(out, [call("file.createText", ["path": .string("summary.txt"), "text": .string("Launch moved to January.")])])
        // The model wrote it itself: nothing added.
        let own = [call("file.createText", ["path": .string("summary.txt"), "text": .string("x")])]
        XCTAssertEqual(PlanRepair.secondTurn(own, answer: nil, request: request, firstCalls: first, toolIds: tools), own)
        // No read in the first turn, or the first turn already wrote: nothing added.
        XCTAssertEqual(PlanRepair.secondTurn([], answer: "hi", request: request, firstCalls: [], toolIds: tools), [])
        XCTAssertEqual(PlanRepair.secondTurn([], answer: "hi", request: request, firstCalls: first + own, toolIds: tools), [])
        // Without file.createText the reply stays a reply.
        XCTAssertEqual(PlanRepair.secondTurn([], answer: "hi", request: request, firstCalls: first, toolIds: ["file.readText"]), [])
    }

    func testDeleteFollowsTheUsersWord() {
        let tools: Set<String> = ["file.trash", "file.deletePermanent"]
        let targets: [String: JSONValue] = ["targets": .array([.string("Scratch/a.tmp")])]
        XCTAssertEqual(PlanRepair.deleteAsAsked([call("file.trash", targets)], request: "permanently delete everything in Scratch", toolIds: tools),
                       [call("file.deletePermanent", targets)])
        XCTAssertEqual(PlanRepair.deleteAsAsked([call("file.deletePermanent", targets)], request: "split contract.pdf then trash the original", toolIds: tools),
                       [call("file.trash", targets)])
        XCTAssertEqual(PlanRepair.deleteAsAsked([call("file.deletePermanent", targets)], request: "empty the trash", toolIds: tools),
                       [call("file.deletePermanent", targets)])
        // Plain "delete" leaves the model's choice alone.
        XCTAssertEqual(PlanRepair.deleteAsAsked([call("file.deletePermanent", targets)], request: "delete a.tmp", toolIds: tools),
                       [call("file.deletePermanent", targets)])
        XCTAssertEqual(PlanRepair.deleteAsAsked([call("file.trash", targets)], request: "delete a.tmp", toolIds: tools),
                       [call("file.trash", targets)])
    }
}
