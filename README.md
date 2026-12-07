# Sevo

Sevo is a local-first AI operator for your computer. You ask for something in plain
language ("merge these PDFs", "find duplicate photos in Downloads", "who wrote this
paper?") and Sevo plans the steps, shows you what will change before it acts, records
what it did, and restores what can be restored.

> **Status: pre-alpha.** Milestones M0 to M5 are done and M6 (files and documents) is in
> progress. There is no release yet, and nothing here is ready for everyday use. The name
> "Sevo" is a working name; the app and the code use the neutral `Op` prefix until the
> product name is final.

## What makes it different

- **Local first.** Models run on your machine (Qwen3.5-4B by default, through MLX or
  llama.cpp). Sevo calls no cloud AI service and sends no telemetry.
- **Safety outside the model.** The model only proposes steps. A separate safety engine
  (`OpSafety`) derives each step's risk from facts about the tool, tracks where every
  argument came from, and asks you to confirm anything risky on screen, right before it
  runs. Text from files, web pages or the clipboard can never quietly trigger a
  destructive action.
- **Receipts and undo.** Every change is written to a local journal with an Action
  Receipt. Moves go to the Trash, not into oblivion, so most actions can be put back.
- **Network on your terms.** Only one module (`OpNetwork`) may open a connection, every
  request is logged in Network Activity, and web lookup is off until you turn it on.
- **Declarative Skills.** Skills are manifests that describe tools; they cannot ship
  executable code.

The rules every change must follow are in [AGENTS.md](AGENTS.md).

## Platforms

| Platform | State |
| --- | --- |
| macOS 26 or later, Apple Silicon | Main target. Menu-bar app with a Quick Panel (Option+Space), task workspace and settings. |
| Windows x64 | Early shell: WinUI 3 app over the same Swift core (Ctrl+Alt+Space). See [Apps/OpWin](Apps/OpWin/README.md). |
| Linux | The portable core (contracts, safety engine, storage, Skills) builds and is tested in CI. No app. |

Testing the alpha? Start with the [tester guide](docs/testers/README.md).

## Repository layout

| Path | What |
| --- | --- |
| `contracts/v0` | JSON Schema contracts: tools, Skill manifests, plan steps, confirmations, Action Receipts, risk rules. The source of truth. |
| `conformance/` | Safety conformance cases: expected engine decisions with tool fixtures |
| `Sources/OpCore` | Shared types that mirror the contracts |
| `Sources/OpSafety` | The safety engine: risk derivation, data-flow origins, previews, confirmations |
| `Sources/OpJournal`, `Sources/OpStorage` | Change journal, receipts and the SQLite store |
| `Sources/OpTools`, `Sources/OpDocuments` | Typed tools for files and PDFs |
| `Sources/OpNetwork`, `Sources/OpWeb` | The only network path, and opt-in web lookup |
| `Sources/OpInference`, `Providers/` | The inference interface and the MLX and llama.cpp providers |
| `skills/`, `catalogue/` | Built-in Skill manifests and the model catalogue |
| `evals/`, `Tools/OpEval` | Eval tasks, prompt-injection cases, the eval runner and recorded results |
| `Apps/OpMac`, `Apps/OpWin` | The macOS and Windows apps |
| `docs/` | Design notes, feasibility reports, release runbook, licensing review |
| `third_party/` | Licence registry for every dependency; generates `THIRD_PARTY_NOTICES.md` |

## Build

You need Swift 6.2 or later. The core also builds on Linux; the Mac app needs macOS 26 on
Apple Silicon with Xcode installed.

```sh
git clone https://github.com/gagan100311/sevo.git   # keep the folder name "sevo"
cd sevo
swift build
swift test
```

The checks CI runs on every pull request:

```sh
scripts/network_lint.sh
scripts/core_portability_lint.sh
python3 -I scripts/third_party.py --check .
python3 -I scripts/validate_contracts.py contracts   # needs: pip install jsonschema
python3 -I scripts/check_conformance.py .
python3 -I scripts/check_evals.py .
```

Run the Mac app (ad-hoc signed, local only):

```sh
Apps/OpMac/scripts/make-app.sh && open Apps/OpMac/build/Op.app
```

Models are not in the repository. See [Providers/README.md](Providers/README.md) for where
to put them and how to run the inference smoke tests, and [evals/README.md](evals/README.md)
for the eval runner. The Windows build is described in [Apps/OpWin](Apps/OpWin/README.md),
and signed Mac releases in [docs/release/mac-alpha.md](docs/release/mac-alpha.md).

## Contributing

Issues and pull requests are welcome. Please read [CONTRIBUTING.md](CONTRIBUTING.md) first,
and report security problems privately as described in [SECURITY.md](SECURITY.md).
Everyone taking part agrees to the [Code of Conduct](CODE_OF_CONDUCT.md).

## Licence

[MPL 2.0](LICENSE). Third-party software and models are listed, with their licences, in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md); the apps show the same list under About
and Acknowledgements.
