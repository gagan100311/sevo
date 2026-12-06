# App Store sandbox feasibility probe (M0)

**Result: app control works only in the Direct edition.** With trust granted, the sandboxed app is still refused when it reads another app's window (AXError -25204), while the Direct app succeeds (AXError 0). Picked folders, clipboard, model download and Apple Foundation Models work in both. The App Store edition is therefore a reduced "files and chat" product, as the PRD's matrix assumed, and app automation is Direct-only.

Runs on the owner's MacBook Pro, macOS 27.2.1 (26B7131), ad-hoc signed, 6 December 2026. Each probe ran twice: sandboxed (App Store edition) and unsandboxed (Direct edition).
1. `build.sh`, no permissions granted.
2. `build.sh --interactive`, with a folder picked in the open panel.
3. `build.sh` with Terminal granted under Privacy & Security > Device Control and Data Access (the macOS 27 name for Accessibility). The probe is started from Terminal, so macOS checks Terminal's grant; both apps reported `AXIsProcessTrusted=true`.

| Capability (PRD matrix) | Sandboxed | Direct | Reading |
| --- | --- | --- | --- |
| Sandbox applied | Yes, own container | No | Probe is valid |
| Accessibility, untrusted | AXError -25204 | AXError -25211 (API disabled) | Expected |
| Accessibility, trusted | **AXError -25204 (cannot complete)** | **AXError 0, focused window read** | The sandbox blocks AX even when trusted. UI automation is Direct-only |
| Event posting / listening, trusted | Preflight true | Preflight true | The OS allows it; App Review 2.4.5 still makes auto-paste Direct-only |
| Read ~/Documents without a picker | Sees only its container's empty Documents | Lists the real folder (6 items) | Confirms "user-selected folders only" |
| User-selected folder (picker + security-scoped bookmark) | Works: listed, wrote, trashed a file | Works | File work is fine in both editions |
| Clipboard read | Works | Works | As expected |
| Model download to app storage | Works (HTTP 200, into the container) | Works | Downloads feasible; App Review policy not tested |
| Apple Foundation Models | Available | Available | Candidate provider usable in both editions |
| Login item (SMAppService main app) | Not found (ad-hoc build in a build folder) | Not found | Needs a signed app in /Applications |
| Background scheduler | Created | Created | Firing not observed |

## macOS 27.3 permission split
Apple is splitting Device Control and Data Access into **Accessibility** and **System & App Protection Override** in macOS 27.3 ([Apple developer news](https://developer.apple.com/news?id=oqng0zjk); summary at [mjtsai.com](https://mjtsai.com/blog/2026/11/17/system-app-protection-override/)). What is public so far:
- Override is the broad "control your Mac, apps and settings" grant. Apps using it show a blue menu bar indicator, and users can limit it to chosen apps or set it to ask every time.
- Accessibility is aimed at assistive apps. Their developers can request an entitlement to keep pre-27.3 access; it is not yet clear whether general automation apps qualify. Synthetic keystrokes (auto-paste) appear to stay under Accessibility.
- Entitlement names and the exact API split are not published yet.

What it means for Sevo (Direct edition):
1. Plan for app control to need System & App Protection Override on 27.3+, with the indicator visible while Sevo acts. That fits the PRD's transparency goals; onboarding copy and the permission flow must name it.
2. Support "only these apps" and "ask every time" grants: the tool registry must treat app control as possibly limited per target app and fail with a clear recovery message, not a crash.
3. Re-run this probe on 27.3 when it ships, granting each setting separately, to map AXUIElement reads, AX actions and CGEvent posting to the new settings.
4. Track Apple's entitlement docs; if one is needed, apply before the public alpha (M6).
5. The App Store edition is unaffected in practice: it cannot use AX in the sandbox anyway.

## Still to run
- Signed build with a Developer ID, installed in /Applications, to test login items and background scheduling (needs an Apple Developer account; later milestone).
- The 27.3 re-run above.

## App Review risk (not testable here)
A clipboard manager was rejected under guideline 2.4.5 for posting keystrokes, so auto-paste stays Direct-only whatever the sandbox allows.

## Recommendation
Ship Direct first as the full product. Keep the App Store edition as a later, reduced edition (picked folders, documents, chat, no app control); decide its timing (proposal 16) at the alpha gate.
