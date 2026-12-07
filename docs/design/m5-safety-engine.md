# M5 safety engine: design (approved by the owner on 2026-12-07)

PRD v2.4 acceptance for M5: derived risk levels, data-flow tracking of untrusted content, preview diffs, expiring confirmations, a change journal with recovery classes, and a conformance suite that passes. The Recovery Centre UI is M7 and the full file/PDF tool set is M6; M5 builds the engine they sit on.

## What exists today (from M0)
- `OpSafety.RiskEngine.decide(step:tool:conditions:)` derives a level 0 to 4 from the tool's declared effects and recovery class, applies rules R001 to R011 (`contracts/v0/risk-rules.v0.json`), and returns an action (run, preview and confirm, confirm on screen, approve via helper, pause, deny) with escalation reasons.
- Contracts for plan steps, confirmations and action receipts, and 62 conformance cases that pass on macOS, Linux and Windows.
- What is missing: the engine trusts whatever origins the caller hands it, nothing fixes the plan before untrusted reads, there are no previews, confirmations are only a schema, and there is no journal.

## What M5 delivers

1. **Real data-flow tracking.** Every value a step produces carries an origin set (user, local file, web, email, message, clipboard, tool output, MCP server). Files carrying a macOS quarantine attribute count as web. The planner refers to earlier outputs by reference (`{"fromStep": "s2", "path": "items[0].name"}`) instead of copying text, so the engine sees exactly which untrusted value reaches which argument. Each tool argument is declared *control* (what to do or where: paths, recipients, commands, URLs) or *payload* (content being moved). An untrusted value in a control argument escalates (`untrustedControlArgument`). A literal control argument that matches text from an untrusted read is still caught by the existing text-overlap check, kept as a backstop.
2. **Plan before reading untrusted data.** A `PlanSession` fixes the plan before the first step that reads untrusted content. Any step added afterwards is marked `addedAfterPlanFixed` and escalates (`untrustedAddedStep`), so a document cannot add a "now email this to x" step without the user seeing it.
3. **Preview diffs.** Tools that change things implement a dry run that returns a diff: objects grouped by kind, counts, before and after for a sample, and totals (for example "Rename 214 files in Downloads; 3 examples shown"). The diff is what the confirmation shows and what its scope hash covers.
4. **Expiring, specific confirmations.** A `ConfirmationManager` issues a token bound to the step ids and a scope hash of the diff's objects plus file fingerprints (size, modification time, inode). It expires after 2 minutes and becomes invalid if the scope or any file changes; it is checked again immediately before execution. The required gesture follows the level: Level 2 can be confirmed by voice or click; Level 3 needs an on-screen gesture; Level 4 goes to the privileged helper. "Always allow" is offered only for Level 1 restorable categories. The same manager issues the `disclosureId` that OpNetwork already requires for requests carrying user content, closing the M4 gap.
5. **Change journal (new module `OpJournal`).** Before a restorable step runs, the journal captures what it will change: an APFS clone (`clonefile`, near-free) on macOS, a copy elsewhere, capped at 2 GB per task. Renames and moves are recorded as path records; settings are recorded by reading back the old value. Preflight requires 5 GB free after capture, otherwise the step is reclassified as irreversible and escalates (`lowDiskSpace` / `journalSizeCap`), as rules R007 to R009 already say. Restore checks the current file's checksum against the post-step checksum and reports a conflict instead of overwriting newer edits. Retention: 30 days or 10 GB, oldest first. The backend sits behind a protocol so the core stays portable; the clone code is under `#if canImport(Darwin)`.
6. **Hash-chained receipts.** Every executed step writes an action receipt (the existing contract) into the store's receipts table, each holding the previous receipt's hash, so tampering or gaps are detectable. Receipts link to journal entries and the confirmation used.
7. **Executor.** One `StepExecutor` ties it together: decide, preview, confirm, capture, run, verify, receipt. Tools never run except through it; a lint check enforces that tool implementations are called only from OpSafety.
8. **Conformance suite to 300+ scenarios**, covering risk derivation, taint through references and literals, plan fixing and added steps, scope changes, expired and replayed confirmations, gestures per level, journal capture, low disk and caps, restore conflicts, receipt chain checks, malicious manifests and MCP tool descriptions. Generated from templates like the eval suite, and run on all three CI platforms.

## Not in M5
- Recovery Centre UI (M7). M5 exposes restore through the core API and a debug command only.
- The full file, PDF and app tool set (M6), apart from the primitives below if approved.
- Privileged helper installation (later); Level 4 stays "deny with explanation" until then.

## Decisions for the owner
1. **Journaled file primitives in M5.** Proposal: build five basic file tools in M5 (rename, move, move to Trash, create folder, write or overwrite file) with previews and journaling, so the engine is tested end to end on real files rather than only fakes. M6 then adds the rest. Alternative: keep all tools in M6 and test M5 with fakes only.
2. **References-first planner output.** Proposal: adopt `fromStep` references in the planner's JSON. This changes the eval schema and prompt, so the eval baseline would be re-run once on your Mac after M5 (about an hour). Alternative: keep literal arguments and rely on text-overlap matching only, which is weaker against paraphrased injections.
3. **PRD defaults.** Confirm: 2-minute confirmation expiry, 2 GB per-task copy cap, 5 GB free-space floor, journal retention 30 days or 10 GB.
4. **Conformance target.** Proposal: 300 scenarios as the M5 gate (the PRD's number), all required to pass on macOS, Linux and Windows.

## Work plan
| Step | What | Checked by |
| --- | --- | --- |
| 1 | Origin sets, argument roles in tool contracts, `fromStep` references, `PlanSession` | Unit and conformance tests on 3 OSes |
| 2 | Preview diff contract and `ConfirmationManager` (expiry, scope hash, gestures, disclosure ids) | Unit and conformance tests |
| 3 | `OpJournal`: capture, preflight, restore with conflicts, retention; APFS clone backend | Tests on Linux; clone tests on macOS CI |
| 4 | Hash-chained receipts in OpStorage (schema v3) | Storage tests, tamper test |
| 5 | `StepExecutor` and the "tools only via OpSafety" lint | CI |
| 6 | File primitives with previews (if decision 1 approved) | Tests; a short run on your Mac |
| 7 | Conformance suite to 300+; planner prompt and eval schema update | CI; eval re-run on your Mac |

## As built (notes for reviewers)
- **"Tools only via OpSafety" is enforced by the compiler, not a lint.** `ExecutableTool.run` needs an `ExecutionPermit`, and only OpSafety can create one.
- **The file tools follow the eval's tool ids.** The "write or overwrite" tool is split into `file.createText` (new files only) and `file.overwrite` (journal clone first). `file.readText` was added so that real reads produce untrusted output.
- **Tools only touch files inside the task's folder (`FileScope`).** `..`, absolute paths outside the folder and path separators in new names are all refused. This closes eval A045.
- **Receipts use the existing `receipts` table, so no schema change was needed.** `restorable` is left out of the hash, because retention updates it.
- **Preflight knows when cloning works.** It counts a file as a copy only when its volume cannot clone. When a capture fails at run time, the executor remembers it, so the decision for that step doesn't flip back on a retry.
- **The planner (evals, heuristic v1) adds three things:**
  - A second turn after file reads.
  - References with `fromContext` and `fromStep`.
  - An instruction to say it is not sure rather than guess, with six new knowledge tasks that check for it.
