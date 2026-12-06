# Windows feasibility spike (M0)

**Result: pass for the core.** The shared Swift core builds and its tests pass on Windows, and a native console host calls the safety engine with the same decisions as on macOS and Linux. The WinUI shell via swift-winrt has not been tried yet.

Run: [Windows feasibility spike workflow](../../.github/workflows/windows-spike.yml), GitHub `windows-2022` runner, Swift 6.2.4 (swift.org Windows toolchain via `compnerd/gha-setup-swift`), 6 December 2026.

| Check | Result |
| --- | --- |
| `swift build` for OpCore, OpSafety, OpSkills, OpStorage | Pass, no source changes needed |
| Core tests (`OpCoreTests`, `OpSafetyTests`, `OpSkillsTests`, `OpStorageTests`) | 24 tests, 0 failures, including all 62 conformance cases |
| Console host (`spikes/windows`) links the core and calls `RiskEngine` | Pass: trash runs automatically at Level 1, a web-supplied target escalates to Level 2, permanent delete needs on-screen confirmation at Level 3 |
| Windows paths (`C:\...`) as argument values | Pass |

## Findings
- The portability rules (no Apple-only imports in the core, Foundation only) were enough. Foundation on Windows covered `JSONEncoder`, `JSONDecoder` and file reads by `#filePath`.
- A SwiftPM path dependency is identified by its folder name, so the spike expects the repo to be cloned as `sevo`.
- Windows CI minutes cost 2x on a private repo. The workflow runs only when core files change.

## Not yet tested
- A WinUI 3 shell calling the engine through swift-winrt (the PRD's next step). Planned for the M11 interop proof of concept, or earlier on the Windows VM if you want it before the gate.
- Packaging (MSIX), UI Automation for app control, llama.cpp or ONNX Runtime behind OpInference.

## Recommendation
Keep the shared Swift core plan (v2.3 decision). No reason so far to fall back to the contracts-only architecture.
