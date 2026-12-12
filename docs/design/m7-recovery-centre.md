# M7 Recovery Centre: design (approved by the owner on 2026-12-09)

PRD v2.4 acceptance for M7: a restore UI, receipts with recovery classes, and conflict-aware restore. Post-alpha workstream A (approved 2026-12-09) adds receipt history, restore of any past task, retention controls, and the UI on both Mac and Windows.

This doc covers what exists, what is missing, the design, the decisions, and the PR plan. The owner approved it on 2026-12-09, with all four decisions as recommended.

## What exists today (M5 and M6)

- **Journal (`OpJournal.Journal`).** Captures prior state before every restorable step: an APFS clone on the Mac, a copy elsewhere. It records moves and renames as path records and records settings by reading back the old value. Its index is a JSON file in `<data>/Journal/`, kept apart from SQLite. `restore(stepId:taskId:force:)` puts back a step or a whole task, newest first. It compares checksums and reports a conflict for any file changed since the step. `prune()` removes entries by age (30 days) and size (10 GB).
- **Receipts.** `StepExecutor` writes one hash-chained `ActionReceipt` per step into the store's `receipts` table. Each receipt holds the tool, risk level, recovery class, any reclassification, an object summary with samples, journal entry ids, `restorable` and `restorableUntil`. `SQLiteStore.markUnrestorable(journalEntryIds:)` exists so that pruning can flip `restorable` without breaking the chain.
- **Undo for the last task only.** The Mac (`TaskCenter.undo`) and Windows (`op_task_undo`) result cards have an Undo button. It works only while that run is still in memory, and offers just two outcomes: leave conflicts alone, or `force`, which overwrites them.
- **Product copy already promises it.** The voice guide's "task done" line says "You can restore them from Recovery for 30 days."

## Gaps found while reading the code

1. **Retention never runs.** Nothing calls `Journal.prune()` or `markUnrestorable`, so the journal grows without limit and receipts never show that a restore has expired.
2. **There's no way back to an older task.** Once the app restarts or a new task runs, the journal still holds the old entries, but no screen can reach them.
3. **Conflicts are all-or-nothing.** `force` overwrites newer edits, which goes against the PRD ("nothing is overwritten silently"). The PRD's three choices are missing: keep current, restore as a copy, or skip.
4. **Restores leave no record.** A restore writes no receipt, so the history can't show that a task was undone, and the restore itself can't be undone.
5. **Steps that depend on each other aren't checked.** Restoring step 1 of "rename a to b, then edit b" fails on a checksum conflict, and the user isn't told why. The same goes for a later task that touched the same file.
6. **Windows Trash grows without limit.** `FolderTrash` moves items into `<data>/Trash/`, and nothing ever empties it.
7. **Setting restores are dropped.** `RestoreReport.settingsToRestore` is returned, but no caller writes the values back. No M6 tool changes settings yet, so this is a latent gap.

## What M7 delivers

### 1. Core: `OpRecovery` (a new portable module)

`OpRecovery` is a new module that sits above OpJournal, OpStorage and OpSafety. Both apps call it; neither touches the journal directly any more. It imports no Apple-only framework and joins `scripts/core_portability_lint.sh`.

- **`RecoveryCatalog`** joins the `tasks` and `receipts` tables with the journal index. For each task it returns:
  - the request text and time
  - the steps in order, each with its recovery class and the reason if it was reclassified
  - the objects changed (counts and samples)
  - the task's restore state: all restorable, partly restorable, not restorable, already restored, or expired
  - when the restore window ends
  - bytes held in the journal
- **`RestorePlan`** is built before anything is touched, and works like a preview diff. For each journal entry it gives the action (put back, move back, remove a created file, write a setting back), and its status from a dry check:
  - **ready:** unchanged since the step
  - **changed since:** the file has newer edits
  - **original location taken:** something new is now where the file used to be
  - **gone:** the item is no longer there, for example emptied from the Trash or on a volume that isn't mounted
  - **depends on later steps:** a later step or task touched the same path

  The plan lists those later steps, so the UI can offer "also restore the 1 later step that changed this file".
- **Per-item resolutions** replace `force`, following the PRD:
  - *Keep current:* the default for any conflict.
  - *Restore as a copy:* writes `name (restored).ext` next to the file, or next to the original location for moves.
  - *Skip.*

  For a file the task *created* and the user later edited, the options are keep, or move it to the Trash. Sevo never deletes it outright.
- **Restore is a step too.** Restores run through `StepExecutor` as a built-in tool, `recovery.restore`. That gives four things:
  - a receipt in the same chain
  - a risk decision (always Level 1 restorable, because the restore captures the current state first; a clone on APFS)
  - a "Restore again" path if the user changes their mind
  - the same "tools only via OpSafety" guarantee

  The new tool gets a tool definition with examples under `contracts/examples` and conformance cases, following AGENTS.md. It is an additive change, so the contract version stays at v0.
- **Retention wiring.** `RecoveryCatalog.applyRetention()` runs at launch, after each task, and once a day while the app runs. It calls `Journal.prune()`, then `markUnrestorable` with the removed ids, and on Windows it also empties expired Sevo Trash items (see decision 3).
- **Journal API additions.** These are additive; the current call stays for compatibility:
  - `plan(entryIds:)`
  - `restore(plan:resolutions:)`
  - `remove(taskId:)` for "Forget this task's copies"
  - `bytes(taskId:)`
- **Settings write-back.** `RestoreReport.settingsToRestore` is applied through the store's settings table, for keys that Sevo owns. Writing back other system settings waits for a tool that changes them.

### 2. Mac UI: a "Recovery" window (SwiftUI)

- **How to open it:**
  - **Menu bar:** a "Recovery…" item next to "Last Task" and "Network Activity".
  - **Settings:** a "Recovery" section with an "Open Recovery" button.
  - **Result card:** "See in Recovery" on every task result.
  - The Quick Panel itself does not change in v1.
- **Layout:** a list of tasks on the left, newest first, grouped Today, Yesterday, This week, Older. Each row shows the request, time, a status badge (Restorable until 8 Jan, Partly restorable, Can't be restored, Restored, Expired), and a search field over request text and file names. The detail pane on the right shows each step with plain wording ("Moved 14 files to the Trash"), its recovery class, sample files and "Show in Finder".
- **Actions:**
  - **Restore task** and **Restore this step** open a restore sheet that lists what will happen. Conflicts are grouped at the top, each with its three choices and a "Same for all" option.
  - For compensatable steps there is an **Offset this** button that runs the compensating tool as a new task. No M6 tool is compensatable yet, but the UI handles it.
  - Irreversible steps say plainly why they can't be restored, using the receipt's reclassification reason, for example "The journal was full, so no copy was kept."
- **Footer:** "Journal: 1.2 GB of 10 GB · copies kept 30 days" and a link to the retention settings.
- **Copy** follows `docs/design/voice.md`, and the restore result reuses the existing Undo text.

### 3. Windows UI: a "Recovery" page (WinUI 3)

- The same model and wording as the Mac. It is a new page in the Task Workspace window, reached from the tray menu and from the result card.
- **Bridge 0.9.0 adds:**
  - `op_recovery_tasks(query, limit)`
  - `op_recovery_task(id)`
  - `op_recovery_plan(json)`
  - `op_recovery_restore(json)`, polled like `op_task_state`
  - `op_recovery_retention_get/set`
  - `op_recovery_forget(id)`

  All of them pass JSON in the existing style.
- "Show in Explorer" replaces "Show in Finder". Items in Sevo's own Trash show "In Sevo's Trash" rather than the Recycle Bin.

### 4. Retention controls (both platforms)

- **Keep copies for:** 7, 30 (default), or 90 days.
- **Size limit:** 2, 5, 10 (default), or 25 GB, oldest removed first. Both are stored in the `settings` table, and `JournalLimits` reads them.
- **Per task:** "Forget copies for this task". This frees space, and the task becomes "Can't be restored".
- **Clear all copies:** a Level 3 confirmation in the Calm professional style ("Remove all restore copies? 1.2 GB. Past tasks can't be restored after this.").
- **Receipt history** is kept separately from the copies (see decision 2).

### 5. Proof that restore works (PRD: "labelled restorable only after its restore tests pass")

- A restore test matrix covering every journaled tool: rename, move, trash, create folder, create text, overwrite, and the M6 document tools that write files. Each tool is tested against six scenarios:
  - unchanged
  - edited after
  - moved after
  - deleted after
  - original location taken
  - Trash emptied
- It runs as Swift tests on macOS, Linux and Windows CI, plus APFS clone cases on macOS CI.
- If a tool fails its row, its receipts say "Can't be restored" until it passes. `Executor.usesJournal` gains a per-tool "restore verified" list.
- The M6 eval is not touched.

## Shared code and coordination with other threads

- **No SQLite schema change is needed.** Tasks, receipts and settings already hold everything; the journal keeps its JSON index. If a list query gets slow, `CREATE INDEX receipts_task ON receipts(task_id)` is the only candidate. It would go in after workstream B's schema bump, in a separate PR.
- **The Quick Panel is not touched in v1.** A typed "undo that" command is a possible later addition, coordinated with workstream D.
- **Files that do change:**
  - **Mac app:** the menu, the result card, and a new window.
  - **Windows bridge:** a minor version bump (0.9.0; voice, folder knowledge and the updater took 0.6.0 to 0.8.0).
  - **Windows Workspace window:** a new page.
  - **`TaskCenter` and `TaskRuns` undo:** these move onto `OpRecovery`.
- The release build, PR 49 and the M6 eval are left alone.

## Decisions (approved as recommended on 2026-12-09)

1. **Is restore itself undoable?** I propose that restores run as `recovery.restore` steps that capture the current state first, so a restore can be undone and shows in the history. This costs near nothing on APFS and a copy elsewhere. The alternative is a plain restore with only a receipt, which is simpler, but a mistaken restore can't be reversed.
2. **How long are receipts kept?** I propose keeping receipts (the history, without copies) for 1 year, or until you press "Clear history", which starts a new chain and records that it did. The alternatives are to keep them forever (they are small) or to tie them to the 30-day copy window.
3. **What happens to Windows Trash?** I propose keeping Sevo's own Trash folder, because a restore from it is reliable. Retention would empty items whose restore window has ended, and the app would say so in Recovery and in first-run text. The alternative is the real Recycle Bin through `IFileOperation`. Users know it better, but restoring from it programmatically is fragile, and Windows can purge it silently when it's full.
4. **Defaults and choices.** Confirm 30 days or 10 GB as the defaults (PRD), the choices 7/30/90 days and 2/5/10/25 GB, and "Keep current" as the default answer to a conflict.

## Work plan

| PR | What | Checked by | Your time |
| --- | --- | --- | --- |
| 1 | `OpRecovery`: catalog, restore plan with dependents, resolutions, restore-as-copy, `recovery.restore` tool and receipt, retention wiring, settings write-back | Unit tests and the restore matrix on 3 OSes | Review |
| 2 | Mac Recovery window, menu item, "See in Recovery", retention settings; `TaskCenter` undo moves onto `OpRecovery` | macOS CI build; screenshots from CI | Review |
| 3 | Windows bridge 0.9.0 and the WinUI Recovery page; `TaskRuns` undo moves onto `OpRecovery`; Sevo Trash retention | Windows CI build and self-test | Review |
| 4 | Hands-on check: run, edit, restore and conflict on real files | About 30 min on your Mac (only with your go) and 30 min on the Windows VM | About 1 h |

The estimated total is two to three weeks of background work. About 2 hours of your time goes to reviews and the two hands-on checks.

## Not in M7

- Restoring app-internal state, cloud-synced copies, or other apps' changes (PRD: labelled compensatable or irreversible).
- Pinning a task so it never expires (possible later).
- An "undo that" voice or Quick Panel command (later, with workstream D).
- Exporting receipts (possible later; the hash chain already makes exports checkable).

## As built (notes for reviewers)
- **The restore core shipped in #50, and the Mac and Windows UI in the PR after it.**
- **Bug fixed along the way.** Journal lookups and sealing now use task id plus step id. Step ids repeat across tasks, so a receipt could pick up another task's journal entries.
- **How a restore task is linked to the task it restored.** A restore task is stored with `inputMode = "restore:<task id>"`, so no schema change is needed.
- **Windows bridge 0.9.0.**
  - `op_recovery_restore` runs synchronously, because restores are quick.
  - If the engine wants approval (the journal can't capture the current state), the restore doesn't run, and the reply says why.
  - `op_task_undo` never overwrites. When a file changed since the task, it sets `needsRecovery`, and the shell opens Recovery.
- **Confirmations.** "Forget copies", "Clear all copies" and "Clear history" each need a click on a confirmation dialog, on both platforms. On Windows they also delete the items those tasks moved to Sevo's Trash.
- **History retention.** Tasks and receipts are kept for 365 days. Old receipts are removed from the start of the chain, and a checkpoint stored in `settings` (`receipts.checkpoint`) keeps the rest verifiable. The chain is never emptied. "Clear history" starts a new chain and records `history.clearedAt`.
