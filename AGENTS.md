# AGENTS.md

Rules for any coding agent (Codex, Claude) or contributor changing this repository.

## Before changing code
- Read this file and the contracts in `contracts/v0`. The schemas are the source of truth; Swift types in `OpCore` mirror them.
- Implement only the approved milestone scope. Never change a product decision silently: raise it with the owner.

## Non-negotiable rules
1. **Safety outside the model.** The model proposes, `OpSafety` decides, typed tools execute. Nothing (model, Skill, workflow, MCP client, UI) may bypass the engine.
2. **Risk is derived, not declared.** Tools state facts (effect, destructive, recovery class). Never add a field that lets a tool or Skill lower its level. `riskFloor` may only raise it.
3. **Destructive-action invariant.** No destructive, irreversible or potentially unrecoverable action runs without fresh, specific, on-screen confirmation immediately before execution. `testDestructiveInvariantHoldsForAllConditions` must keep passing.
4. **Untrusted content.** Every argument value carries its origins. Untrusted content in a control argument, or a step added by untrusted content, escalates to at least Level 2.
5. **Network only through OpNetwork.** `scripts/network_lint.sh` enforces it. The two approved exceptions are the updaters, Sparkle in OpMac and WinSparkle in OpWin (`Shell/Updater.cs` only), both gated by the same policy and logged (`docs/network-boundary.md`); add no other.
6. **Portable core.** `OpCore`, `OpSafety`, `OpSkills`, `OpStorage` import no Apple-only framework; they must build on Linux. `scripts/core_portability_lint.sh` enforces it.
7. **Local inference only.** The model runs on this device, or on a machine the user added on their private network (`OpInferenceRemote`, docs/design/network-model-provider.md: private addresses only, through NetworkGate). No call to any external AI service.
8. **No telemetry.** Nothing is sent automatically.

## Every change
- Add unit tests; add conformance cases (`contracts/examples`, later `conformance/`) and eval tasks for new capabilities.
- Contract change: update the schema, its examples (valid and `invalid-*`), and the Swift mirror together. Breaking changes bump the contract version.
- Report: files changed, build and test results, eval deltas, security and licence issues.
- On a machine other sessions also use (a shared Mac checkout), work in your own worktree: `scripts/worktree.sh <branch>` makes `../worktrees/<branch>/sevo` (the folder must be named `sevo`: the Mac packages depend on the root package by that name) with its own build folders and a link to the shared models. Never switch the branch of a checkout you didn't create; another session may be building or running an eval in it.
- New dependencies (SwiftPM, binary, NuGet, vendored code, models, fonts or other assets) need a licence compatible with MPL 2.0 and an entry in `third_party/components.json`; then run `python3 -I scripts/third_party.py .` to regenerate `THIRD_PARTY_NOTICES.md`. CI fails otherwise. Don't copy code from elsewhere without recording it the same way.

## Commands
```sh
swift build && swift test
scripts/network_lint.sh && scripts/core_portability_lint.sh
python3 -I scripts/validate_contracts.py contracts
python3 -I scripts/third_party.py --check .
```
