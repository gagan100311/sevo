# App Store sandbox feasibility probe (M0)

**Result: the PRD's App Store column holds so far.** In the sandbox the app is confined to its container and user-selected files, Accessibility calls fail differently from an untrusted Direct app, and clipboard read, model download and Apple Foundation Models all work.

Run: `spikes/appstore-sandbox/build.sh` on the owner's MacBook Pro, macOS 27.2.1 (26B7131), ad-hoc signed, 6 December 2026. Each probe ran twice: sandboxed (App Store edition) and unsandboxed (Direct edition). No permissions were granted for this run.

| Capability (PRD matrix) | Sandboxed | Direct | Reading |
| --- | --- | --- | --- |
| Sandbox applied | Yes, own container | No | Probe is valid |
| Accessibility (read focused window) | AXError -25204 (cannot complete) | AXError -25211 (API disabled: not yet trusted) | Sandbox fails at a different point than "not trusted"; consistent with Apple's statement that AX is unsupported in sandboxed apps. Confirm by granting AX to both (step 2 below) |
| Event posting (auto-paste) | Not permitted | Not permitted | Untested until permission is granted |
| Read ~/Documents without a picker | Sees only its container's empty Documents | Lists the real folder (6 items) | Confirms "user-selected folders only" |
| Clipboard read | Works | Works | As expected |
| Model download to app storage | Works (726 bytes, HTTP 200, into the container) | Works | Downloads feasible; App Review policy not tested |
| Apple Foundation Models | Available | Available | Candidate provider usable in both editions |
| Login item (SMAppService main app) | Not found (ad-hoc build in a build folder) | Not found | Needs a signed app in /Applications |
| Background scheduler | Created | Created | Firing not observed |

## Probe caveat
`readDocumentsWithoutPicker` reports `ok: true` in the sandbox because the home path resolves to the container. The detail line shows the real outcome. Fix in the probe before the next run.

## Still to run (needs the owner at the Mac)
1. `build.sh --interactive`: pick a folder in the open panel to test security-scoped bookmarks and a write plus Trash inside it.
2. Grant Accessibility and Input Monitoring to both built apps in System Settings, re-run, then remove the grants. This shows whether the sandbox blocks AX even when trusted.
3. Signed build with a Developer ID, installed in /Applications, to test login items and background scheduling.

## App Review risk (not testable here)
A clipboard manager was rejected under guideline 2.4.5 for posting keystrokes, so auto-paste stays Direct-only whatever the sandbox allows.

## Recommendation
Keep the App Store edition as a goal with the reduced capability profile in the PRD. Decide release timing (proposal 16) after steps 1 and 2.
