## What and why

<!-- What this changes and why. Link the issue: "Closes #123". -->

## How it was tested

<!-- Commands you ran and their results. New capabilities need unit tests, conformance cases and eval tasks. -->

- [ ] `swift build && swift test`
- [ ] `scripts/network_lint.sh && scripts/core_portability_lint.sh`
- [ ] `python3 -I scripts/validate_contracts.py contracts`, `check_conformance.py .`, `check_evals.py .`
- [ ] `python3 -I scripts/third_party.py --check .`

## Safety and licences

- [ ] Follows [AGENTS.md](../AGENTS.md): no bypass of `OpSafety`, no declared risk levels, network only through `OpNetwork`, no cloud AI, no telemetry.
- [ ] Contract changes update the schema, its examples and the `OpCore` mirror together.
- [ ] New dependencies, vendored code, models or assets are recorded in `third_party/components.json` (or there are none).

<!-- Eval deltas, screenshots for UI changes, and anything reviewers should look at closely. -->
