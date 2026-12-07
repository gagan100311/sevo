# Op (working name)

A local-first AI operator for macOS: it shows what it will change before acting, records what it did, and restores what can be restored. All AI inference runs on your Mac.

> Status: Milestone 0 (foundation). Nothing here takes actions yet. The final product name is undecided; code uses the neutral `Op` prefix.

## Layout

| Path | What |
| --- | --- |
| `contracts/v0` | JSON Schema contracts: tools, Skill manifests, plan steps, confirmations, Action Receipts, risk rules |
| `contracts/examples` | Valid and deliberately invalid instances (`invalid-*`) used by CI |
| `conformance/` | Safety conformance suite: 62 of 300+ expected engine decisions, tool fixtures, reference checker |
| `evals/` | Eval harness task format, 20 tasks and 10 adversarial cases |
| `Sources/OpCore` | Shared types mirroring the contracts |
| `Sources/OpSafety` | Safety engine (M0 seed: risk derivation, rules R001 to R011) |
| `Sources/OpSkills` | Declarative Skills (M2) |
| `Sources/OpStorage` | SQLite store, receipts, change journal (M1, M5) |
| `Sources/OpInference` | One provider interface; MLX and llama.cpp in M3 |
| `Sources/OpNetwork` | The only module allowed to touch the network (M4) |
| `Apps/` | OpMac app (M1); OpWindows later |
| `docs/` | Feasibility reports and design notes |

## Build

Requires Swift 6 and macOS 26 on Apple Silicon (core packages also build on Linux).

```sh
swift build
swift test
scripts/network_lint.sh
scripts/core_portability_lint.sh
python3 -I scripts/validate_contracts.py contracts   # needs jsonschema
python3 -I scripts/check_conformance.py .
```

## Mac release

Signed, notarised DMG builds with Sparkle updates: see [docs/release/mac-alpha.md](docs/release/mac-alpha.md).

## Licence

[MPL 2.0](LICENSE). Third-party software and models are listed, with their licences, in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md); the apps show the same list under About and Acknowledgements.
