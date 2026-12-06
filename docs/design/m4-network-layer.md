# M4 network layer: design (draft for owner review)

PRD v2.4 acceptance for M4: all app traffic goes through OpNetwork; a network activity log; an offline switch; the network boundary documented. Principles that apply: local inference only, optional and visible internet, no telemetry, personal content never sent without per-action disclosure.

## What M4 delivers

1. **`OpNetwork` is the only door.** One client type, `NetworkGate`, that every network call in the app goes through. Callers must say who they are (`Initiator`: app feature, skill id, tool id, updater, model download) and why (`purpose`, a short user-facing sentence). No other module may open a connection: the existing lint (`scripts/network_lint.sh`) stays, and a test checks that the app target links no other network entry points.
2. **Policy before every request.** `NetworkPolicy` decides each request before any byte leaves:
   - **Offline switch**: when on, every request is refused and logged as blocked. One switch, in the menu bar and Settings.
   - **Per-initiator domains**: a skill may only reach the domains in its manifest's `networkDomains` (already validated in M2). App features have fixed domain lists in code (for example the model catalogue host). Anything else is refused and logged.
   - **HTTPS only**, no redirects to a host outside the allowed list, no credentials in URLs.
   - **Personal content needs disclosure**: a request flagged as carrying user content (file text, clipboard, selected text, contacts) must carry the id of a confirmation the user approved for that action. Without it, refused. Wiring this to the safety engine's confirmations lands in M5; M4 enforces the flag and the token's presence.
3. **Activity log.** Every request, allowed or blocked, becomes one entry in the SQLite store (`network_log` table): time, initiator, purpose, method, host, path (query values redacted, keys kept), bytes sent and received, payload summary (written by the caller, for example "search query, 14 characters"), status or block reason, duration. Kept locally for 30 days by default, configurable; never sent anywhere. A log view in the app lists and filters entries, with an export to JSON for bug reports.
4. **Transport.** The gate wraps `URLSession` (ephemeral configuration: no cookies, no URL cache, no credential storage). The transport sits behind a protocol so tests use a fake and the Windows edition can supply its own.
5. **Model downloads through the gate.** A downloader in OpNetwork fetches model files listed in a model catalogue that ships inside the app bundle (so it is covered by the app's code signature), checks each file's size and SHA-256 against the catalogue, resumes interrupted downloads, and shows the model's licence before starting. We do not use the Hugging Face client inside swift-transformers for downloads, because its traffic would bypass the gate.
6. **Boundary document** (`docs/network-boundary.md`): the PRD's boundary table made concrete, including what is outside the log (Apple system services, MCP servers' own traffic, and network code inside third-party packages that the app never calls). The log is described to users as a record of the app's own network activity, not proof that nothing can leave the Mac.

## Not in M4
- Sparkle update checks: wrapped when signing and updates arrive (M6); the boundary document reserves the slot.
- Web search and connectors: later milestones; they will use the same gate.
- Linking disclosures to real confirmations: M5 (safety engine).
- An independent firewall test in CI: a 1.0 aspiration per the PRD.

## Decisions for the owner
1. **Offline switch default on first launch.** Proposal: **off** (online allowed), because nothing in the app makes requests until the user starts a model download; every request is logged and visible. The alternative is to start offline and ask at the first download.
2. **SHA-256 implementation for portable core.** Proposal: a small self-contained SHA-256 in OpNetwork, tested against the NIST vectors, instead of adding the swift-crypto package. CryptoKit is Apple-only and the core must also build on Linux and Windows.
3. **Log retention default.** Proposal: 30 days, matching the journal's default.

## Work plan
| Step | What | Checked by |
| --- | --- | --- |
| 1 | `NetworkGate`, `NetworkPolicy`, `Initiator`, fake transport | Unit tests on Linux and macOS |
| 2 | `network_log` table and retention in OpStorage | Storage tests |
| 3 | URLSession transport (macOS and Linux) | Integration test against a local loopback server |
| 4 | Model catalogue, SHA-256, resumable downloader | Hash vectors; download test with the fake transport |
| 5 | OpMac: offline switch, activity log view, export | Run on the owner's Mac |
| 6 | Boundary document; lint extended to check linked frameworks | CI |
