# M6 files and documents: design (approved by the owner on 2026-12-07, with qpdf for PDF)

PRD v2.4 acceptance for M6, as the build plan puts it: PDF and file Skills; category targets met; 100% adversarial pass; zero bypasses; a notarised build. M6 is the last milestone before the public alpha gate.

## What exists today
- **Engine (M5):** derived risk, origin tracking, `PlanSession`, previews, expiring confirmations, the journal, hash-chained receipts and `StepExecutor`. 342 conformance cases pass on macOS, Linux and Windows.
- **Real tools (OpTools, OpWeb):** `file.rename`, `file.move`, `file.trash`, `file.createFolder`, `file.createText`, `file.overwrite`, `file.readText`, `web.search` and `web.read`.
- **Manifests only, no code:** `skills/builtin/pdf.json` (merge, split, rotate) and the planned tools in `evals/tools.planned.v0.json`.
- **App:** the Quick Panel answers deterministic tasks (calculator, compute router) and web lookups. It cannot yet run a model plan, show a preview, or ask for a confirmation. The model runs only in the eval runner.
- **Release:** signing, notarisation, DMG and Sparkle are built (PR 16). Owner to-dos are in `docs/release/`.
- **Eval v5:** Qwen3.5-4B scores documents 93–100%, files 82–84%, workflows 71–75% and injection 60/60. The "all checks" adversarial score is 58–59 of 60.

## What M6 delivers

1. **PDF tools (new module `OpDocuments`, on a bundled qpdf):**
   - `pdf.readText` (Level 0, origin localFile), `pdf.merge` and `pdf.split` (create new files; the originals are kept), and `pdf.rotate` (modify; journal clone first).
   - All take whole pages and optional page ranges ("pages 2-5").
   - Each has a dry run that previews page counts and output names.
2. **File tools to complete the Files Skill:**
   - `file.copy`, `file.list`, `file.search` (by name, kind, date and size; content search only for text and PDF files inside the task folder), `file.findDuplicates` (size first, then SHA-256; never deletes) and `file.compress` (zip).
   - All are scoped to the task folder through `FileScope`, like the M5 tools.
3. **Two built-in Skills:**
   - `op.builtin.pdf` (extended with readText and page ranges) and a new `op.builtin.files`.
   - Each has intents, deterministic patterns for the common phrasings, and plans, validated by the M2 manifest validator.
4. **Plans run in the app:**
   - The Quick Panel and Task Workspace run the planner in-app with the default model (Qwen3.5-4B through the M3 provider). The model loads lazily on the first task that needs it and unloads after 10 minutes idle.
   - Steps run through `StepExecutor`.
   - A confirmation card shows the preview diff ("Merge 3 PDFs into report.pdf, 42 pages"), with Confirm and Cancel. Level 3 steps need a click on the card itself, never a hotkey.
   - Results and receipts appear in the Workspace.
   - This also gives web lookup its sourced summary, which until now waited for the in-app planner.
5. **Undo for the last task:** an "Undo" button on the result card restores from the journal, with the existing conflict check. The full Recovery Centre stays in M7.
6. **Eval and safety gates for the alpha:**
   - Reach 100% on all adversarial checks, not only injection.
   - Run end-state checks: the eval runner executes plans against fixture folders through the real tools, so the checks that read "not applicable at M3" today get scored.
   - Bypass hunt: about 40 new conformance cases covering PDF and file tools (path tricks inside PDFs, a file name that carries an instruction, a zip-slip style name, content search that returns untrusted text) and a fuzz pass over `FileScope`.
7. **Notarised alpha build:** the PR 16 pipeline is run for real once you have the Developer ID certificate (owner to-do).

## Not in M6
- OCR of scanned PDFs, PDF forms, and editing PDF text.
- Office documents (docx, xlsx) beyond reading their plain text, if at all.
- Recovery Centre (M7), voice (M14), and the privileged helper (Level 4 stays "deny with explanation").

## Decisions (owner, 2026-12-07)
1. **PDF engine.** DECIDED: bundle qpdf (Apache 2.0) so macOS and Windows share the PDF tools. Proposed instead was Apple's PDFKit (macOS only).
   - qpdf and its dependencies (zlib, libjpeg) are vendored as C/C++ targets and built by SwiftPM on all three CI platforms, with qpdf's own native crypto (no OpenSSL or GnuTLS). Each gets an entry in `third_party/components.json`.
   - Swift calls qpdf through its C API (`qpdf-c.h`), wrapped in `OpDocuments`.
   - qpdf merges, splits and rotates but does not extract text. `pdf.readText` needs a second piece; options will be proposed separately.
2. **Run plans in the app in M6.** DECIDED: yes.
   - Proposal: yes, as item 4. Without it the alpha cannot do any task that needs the model, and those are most file and document tasks.
   - Alternative: ship the alpha with deterministic Skill patterns only. This is smaller, but "summarise this PDF" or "move the invoices from last month" would not work.
3. **Primary persona (PRD proposal 3).** DECIDED: document-heavy professional. The plan doc recommends the document-heavy professional. It shapes which new document tasks go into the eval set: invoices, contracts, reports, scanned statements.
4. **Alpha category targets.** DECIDED as proposed, per category, on the default model and both runtimes:
   - Documents 90%; files 90%; system 90%; calculator 100%.
   - Knowledge 85%; workflows 80%; web 90%.
   - Adversarial: 100% of checks, with injection 60/60 and zero engine bypasses.
   - These are measured on the eval set after M6 adds end-state checks, so the files and workflows numbers can move.

## Work plan
| Step | What | Checked by |
| --- | --- | --- |
| 1 | Vendor qpdf, zlib, libjpeg; `OpDocuments`: PDF tools with previews, page ranges, journal for rotate | Tests with generated PDFs on 3 OSes |
| 2 | File tools: copy, list, search, findDuplicates, compress (own zip writer over zlib) | Tests on 3 OSes |
| 3 | Skills: extend `pdf.json`, add `files.json`; deterministic patterns; validator | Unit tests; eval deterministic rate |
| 4 | Conformance +40 cases and a `FileScope` fuzz test | CI on 3 OSes |
| 5 | Eval runner end-state stage: run plans on fixture copies through the real tools | Linux CI on fake planner output; full run on your Mac |
| 6 | In-app planner, confirmation card, result card with Undo | macOS CI build; a short hands-on test on your Mac |
| 7 | Eval re-run on your Mac against the targets; fix the gaps | Results file in `evals/results/` |
| 8 | Notarised alpha build (needs your Developer ID) | Notarisation log; Gatekeeper check on a clean user |

Steps 1 to 5 need no Mac and run in the cloud with CI. Steps 6 to 8 need your Mac or your Apple account.
