# Contributing to Sevo

Thanks for your interest. Sevo is pre-alpha and maintained by one person in their spare
time, so the architecture still moves and reviews can take a few days.

## Before you start

- **Open an issue first** for anything larger than a small fix, so we can agree on the
  approach before you spend time on it. Product decisions (scope, defaults, what the app is
  allowed to do) rest with the maintainer.
- Read [AGENTS.md](AGENTS.md). Its rules apply to human contributors as much as to coding
  agents. The short version: the model proposes, the safety engine decides, typed tools
  execute; risk is derived, never declared; network only through `OpNetwork`; no cloud AI
  and no telemetry.
- Security problems go through [SECURITY.md](SECURITY.md), never a public issue.

## Making a change

1. Fork the repository and branch from `main`. Keep the clone's folder name `sevo`
   (SwiftPM path dependencies rely on it).
2. Add unit tests. New capabilities also need conformance cases and eval tasks.
3. Contract changes update the schema in `contracts/v0`, its valid and `invalid-*`
   examples, and the Swift mirror in `Sources/OpCore` together.
4. New dependencies, vendored code, models or assets need a licence compatible with
   MPL 2.0 and an entry in `third_party/components.json`. Then run
   `python3 -I scripts/third_party.py .` to regenerate `THIRD_PARTY_NOTICES.md`.
5. Run the checks before you push:

   ```sh
   swift build && swift test
   scripts/network_lint.sh && scripts/core_portability_lint.sh
   python3 -I scripts/third_party.py --check .
   python3 -I scripts/validate_contracts.py contracts
   python3 -I scripts/check_conformance.py .
   python3 -I scripts/check_evals.py .
   ```

6. Open a pull request and fill in the template. Small, focused pull requests are
   reviewed fastest.

## Skills

Community Skills are declarative manifests only. A Skill that ships scripts or other
executable code is rejected by the manifest validator and will not be merged.

## Licence

Sevo is licensed under the [Mozilla Public License 2.0](LICENSE). By contributing you agree
that your contribution is licensed under the same terms.

## Conduct

Everyone taking part agrees to the [Code of Conduct](CODE_OF_CONDUCT.md).
