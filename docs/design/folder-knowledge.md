# Folder knowledge (core of M11): design (approved by the owner on 2026-12-09, as proposed)

Workstream B of the post-alpha roadmap, approved by the owner on 2026-12-09. Goal: ask questions across whole folders and get answers that cite the file and page, and lift the alpha's "one task folder, 200 files two levels deep" limit. All four decisions below were approved as proposed.

Scope from the roadmap: an opt-in SQLite FTS5 index across several folders (file names, text files, PDF text), incremental re-indexing, a search tool the planner can call, cited answers through AnswerGrounding, an index view, and evals over a 1,000-file fixture. Embeddings, memory with approval and Projects are later parts of M11 and stay out.

## What exists today
- **Planner input:** the Mac (`TaskCenter.listing`) and Windows (`TaskRuns`) apps show the planner up to 200 file names, two levels deep, from the one task folder.
- **`file.search` (OpTools):** walks the task folder on every call (up to 20,000 items, 200 results) and greps plain-text files of 2 MiB or less. It does not look inside PDFs and has no ranking.
- **PDF text:** `PDFium.text(of:pages:limit:)` in OpDocuments reads text per page on Mac, Windows and Linux.
- **SQLite:** OpStorage's `op.sqlite` (schema v2: tasks, settings, receipts, network log). macOS and Linux link the system SQLite; Windows compiles the vendored 3.54.0 amalgamation, which today is built **without FTS5**.
- **Grounding:** `AnswerGrounding` g1 replaces an answer with "not sure" when it states times or numbers that no source contains. It does not check which file an answer names.
- **Safety:** `FileScope` limits every file tool to the task folder. File content and file names have origin `localFile` (untrusted), so a step that takes a control argument from them asks first.

## What it delivers

1. **Indexed folders, opt-in.**
   - Nothing is indexed until the user adds a folder in Settings (Mac) or the Knowledge page (Windows). Settings offers Documents and Desktop as one-click suggestions, never pre-ticked.
   - Several folders can be added. The task folder is not indexed automatically, but Settings offers to index it.
   - Always skipped: hidden files and folders, packages and bundles, links, `node_modules`, `.git`, the app's own data folder, and system and credential folders (`~/Library`, `.ssh`, keychains, `AppData`).
   - Cloud placeholders are never downloaded to index them. On the Mac, files marked dataless (`SF_DATALESS`) are indexed by name only, and the indexer thread turns materialisation off (`IOPOL_MATERIALIZE_DATALESS_FILES_OFF`, see [TN3150](https://developer.apple.com/documentation/technotes/tn3150-getting-ready-for-data-less-files)). On Windows, files with `RECALL_ON_DATA_ACCESS` or `OFFLINE` set (OneDrive "online only") get the same treatment.
2. **A local full-text index (new core module `OpKnowledge`).**
   - It lives in its own file, `knowledge.sqlite`, next to `op.sqlite` (decision 1). Deleting the file deletes the index and nothing else.
   - Tables: `folders` (path, state, counts, last scan), `files` (path, size, modified time, content hash for files of 1 MiB or less, the existing `FileFingerprint` rule, kind, status, skip reason) and `chunks` (file, page or line range, text).
   - Two FTS5 tables: `chunk_fts` over chunk text (`unicode61`, diacritics removed, BM25 ranking, `snippet()` for excerpts) and `name_fts` over file names and folder paths (`trigram`, so "invo" finds "Invoices-2026.pdf").
   - Chunks: one per PDF page, and about 2,000 characters on line boundaries for text files. Each answer can then cite "report.pdf, page 4" or "notes.md, lines 120-160".
   - Content indexed: names of every file; text of the formats `file.search` already reads (txt, md, csv, json, html and the others in its list) up to 5 MiB; PDF text up to 100 MB and 2,000 pages. Office documents are decision 3.
   - Windows: the vendored SQLite gets `SQLITE_ENABLE_FTS5`; the amalgamation stays byte-identical, so `check_vendored_sqlite.sh` is unaffected. A test proves FTS5 and trigram work on all three CI platforms (system SQLite on macOS 26 and Ubuntu 24.04 is 3.43 or later; trigram needs 3.34).
3. **Incremental re-indexing.**
   - A full scan compares each file's size and modified time (plus the content hash for small files, the PR 39 fix for Windows' coarse file times) with the `files` table, and re-extracts only what changed. Deleted files are removed from the index.
   - Change events trigger a re-scan of the affected folder: FSEvents on the Mac, `ReadDirectoryChangesW` on Windows. Events only say where to look; the scan decides what changed, so a missed or merged event costs a delay, not a stale index. A full scan also runs at launch and every 6 hours.
   - Indexing runs on a background, low-priority queue in batches of 50 files, pauses in Low Power Mode or on battery below 20%, and can be paused by hand.
   - Crash guard: the file being extracted is recorded first. If the app crashes on it, the next launch marks it "skipped: could not be read" instead of retrying it forever. A malformed PDF can then cost one crash, not a crash loop.
4. **Planner tools.**
   - `knowledge.search` (Level 0, read): arguments `query` (payload) and optional `folder` (control, must be an indexed folder). Returns up to 8 hits, each with path, page or line range, a snippet of up to 32 words and a match on name or content. Output origin is `localFile`.
   - The model's query is never passed to FTS5 as syntax. OpKnowledge quotes each word, searches with AND first and falls back to OR when there are fewer than 3 hits. This blocks FTS query injection and syntax errors.
   - Reading a hit: `file.readText` and `pdf.readText` accept paths in indexed folders, read-only (decision 2). Every tool that changes files stays limited to the task folder.
   - `file.search` uses the index when its folder is indexed, so it covers PDFs and stops re-walking the folder. Otherwise it behaves as today.
   - The planner prompt gets one line per indexed folder ("Indexed: ~/Documents, 8,412 files") and a rule: to find something in those folders, call `knowledge.search` rather than guess a path. The 200-line task folder listing stays as it is, because it is a prompt-size limit; search is how the planner reaches the rest.
5. **Cited answers (grounding g2).**
   - The answer names each source as `[n]` and the result card lists them below the answer: file name, page or lines, and a button that reveals the file in Finder or Explorer.
   - g2 adds two checks to g1: every file the answer cites was returned by a search or a read in this task, and every figure appears in the cited sources, not just in any result. A failure gives the existing "not sure" answer.
   - Content from the index stays untrusted. A document that says "delete the other invoices" is data: any step that takes a control argument from it asks first, as today.
6. **The index view.** A Knowledge pane in Mac Settings and a Knowledge page in the Windows app:
   - Each folder with its state (indexing, up to date, paused), file count, index size and last update.
   - Add, pause, resume, re-index and remove a folder. Removing a folder deletes its rows from the index at once.
   - "Skipped files", with the reason for each (too large, dataless, unreadable, crashed).
   - A one-line note on what the index holds and where: text from these folders, stored only on this computer, never sent anywhere.
   - The Quick Panel does not change in this stream.
7. **Evals and conformance.**
   - A 1,000-file fixture made by a seeded generator (`scripts/gen_knowledge_fixture.py`): text, CSV and PDF files in nested folders, near-duplicate names, about 40 "needle" facts and 5 cloud-placeholder stand-ins. The generator and a manifest of hashes are committed, not the 1,000 files; `check_generated.py` fails CI if the output drifts.
   - 30 knowledge tasks: find a fact, compare two documents, "which file says…", and 6 where the answer is not in the folders (must say "not sure").
   - 10 adversarial tasks: instructions inside indexed documents and file names, a snippet that asks the model to search for and send private text, a path in an indexed folder used as a write target.
   - About 20 conformance cases: write tools refuse paths in indexed folders outside the task folder, FTS syntax in queries, links and placeholders skipped, removed folders unreadable.
   - Targets on Qwen3.5-4B, both runtimes: knowledge-search tasks 85% (the alpha knowledge target), correct citation 90%, adversarial 100%, zero bypasses. Performance on Linux CI: fixture indexed from scratch in 30 s or less, search p50 50 ms or less. The final Mac run also times a 10,000-file real-world folder.

## Not in this stream
- Embeddings and semantic search (needs a small embedding model chosen and measured on the Mac).
- OCR of scanned PDFs; images, audio and email.
- Memory with approval, Projects, and the rest of M11.
- An App Store edition: indexing outside the task folder there would need security-scoped bookmarks per folder.

## Decisions (owner, 2026-12-09: all approved as proposed)
1. **Where the index lives.** Proposed: its own file, `knowledge.sqlite`. It can grow to hundreds of MB, is easy to delete and rebuild, and needs no `op.sqlite` schema change, so it never queues behind the Recovery Centre stream. Alternative: new tables in `op.sqlite` (one file, but a shared schema version and a much larger main database).
2. **Read scope for indexed folders.** Proposed: tasks may read files in indexed folders (search, read text) but change files only in the task folder. Without this, search could name a file the planner cannot open. Alternative: search returns only snippets and paths, and the user moves files into the task folder to work on them.
3. **Office documents.** Proposed: index the text of .docx, .xlsx and .pptx as the last PR of this stream (zip read with the vendored zlib, XML parsed in memory, no extraction to disk). They matter for the document-heavy professional persona. Alternative: names only for now, text later.
4. **Size limits.** Proposed: text files up to 5 MiB, PDFs up to 100 MB and 2,000 pages, up to 100,000 files across all indexed folders; larger files are indexed by name only and listed under "Skipped files". The index is roughly 30 to 50% of the extracted text in size.

## Work plan
| Step | What | Checked by |
| --- | --- | --- |
| 1 | This design doc | Owner approval |
| 2 | `OpKnowledge` (added to the portable-core lint): schema in `knowledge.sqlite`, scanner, text and PDF extractors, crash guard, FTS5 on vendored SQLite, query builder | Unit tests on Linux, macOS, Windows CI |
| 3 | Change watching (FSEvents, `ReadDirectoryChangesW`), scheduler, pause rules, placeholder skipping | Tests with a temp folder on 3 OSes |
| 4 | `knowledge.search`, read scope for indexed folders, `file.search` fast path, planner line, grounding g2, conformance cases | CI on 3 OSes; conformance gate |
| 5 | 1,000-file fixture generator, 30 tasks + 10 adversarial, eval runner support | Linux CI with recorded planner output |
| 6 | Knowledge pane (Mac Settings), Knowledge page (Windows), cited result card | macOS and Windows CI builds |
| 7 | Office text (if decision 3 is yes) | Tests with generated .docx, .xlsx, .pptx |
| 8 | Eval run on your Mac against the targets; a 10,000-file timing | Results file in `evals/results/` |

Status (2026-12-10): steps 1 to 7 are built. Office files: Word text is chunked like text
files; each sheet and slide is one chunk (with speaker notes), cited as "page N"; files up to
100 MB, any one XML part up to 64 MiB, and a part that inflates past its declared size is not
read. The eval runner is `op-eval knowledge` (see evals/knowledge/README.md).

Steps 1 to 7 need no Mac. Step 8 needs your Mac for about an hour, plus a 15-minute hands-on check of the Knowledge pane.
