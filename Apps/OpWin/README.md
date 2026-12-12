# OpWin: the Windows shell

The Windows edition's desktop shell. A thin **C# WinUI 3** app (`Shell/`) shows the
UI; everything else (tasks, storage, the safety engine) is the shared Swift core,
loaded as **`OpWinBridge.dll`** (`Bridge/`) through a small C interface. The shell
never decides anything itself, so AGENTS.md rule 1 holds on Windows too.

Chosen by the owner on 7 December 2026 over all-Swift WinUI bindings (swift-winui
stopped linking after Swift 6.1) and plain Win32.

## What it does (M0)
- App icon (graphite tile, coral ring and check, same artwork as the Mac app) on the exe,
  notification area and windows: `Shell/Assets/AppIcon.ico`, made by
  `Packaging/icon/make_icon.py`.
- Notification-area icon with a menu: Open Quick Panel, Task Workspace, About and
  Acknowledgements (THIRD_PARTY_NOTICES.md and LICENSE, shipped next to the exe), Quit.
- Global shortcut **Ctrl+Alt+Space** opens the Quick Panel (Alt+Space is the
  Windows system menu; the Mac uses Option+Space).
- Quick Panel in the Coral palette, black-led surfaces with a coral accent (black and #1A1A1A, coral #EC6957, #FF5E4F,
  #DC3535): "Search or Ask" pill, accent line, scope list with Ctrl+1 to
  Ctrl+4, Enter submits, Shift+Enter adds a line, Esc closes. It is built once at
  launch and kept hidden, so opening it is a show.
- Task Workspace window listing recent requests.
- Tasks are stored in `%LOCALAPPDATA%\Sevo\op.sqlite`, the same OpStorage SQLite store
  (schema v2, with the network activity log table) the Mac uses. Windows has no system
  SQLite, so OpStorage compiles in the vendored amalgamation (`Sources/CSQLiteVendored`);
  nothing extra ships next to the exe. A `tasks.jsonl` left by bridge 0.1 is imported on
  first open and renamed `tasks.jsonl.imported`.
- `--self-test [report.json]` checks the core without UI, including three requests that need
  no model (a calculation, a skill route and reading a PDF through the shipped PDFium); `--measure-open N`
  prints warm-open latency as JSON, same shape as `OpMac --measure-open`.

## Build
The shell references only the Windows App SDK WinUI, Foundation and Base packages
(not the metapackage with its AI, ML and Widgets runtimes).

Needs the Swift 6.2+ toolchain for Windows and the .NET 10 SDK. Clone the repo
into a folder named `sevo` (SwiftPM path dependencies use the folder name).

```powershell
pwsh Apps/OpWin/scripts/build.ps1          # Release, x64, self-contained, runs bridge tests
Apps/OpWin/out/x64/OpWin.exe --self-test
Apps/OpWin/out/x64/OpWin.exe               # tray icon appears; press Ctrl+Alt+Space
```
The build is self-contained by default: `out/x64` carries the .NET runtime, the Windows App
SDK runtime, the Swift runtime and the Visual C++ runtime, so the folder (and the CI artifact
`opwin-x64`) runs on a clean PC with nothing to install. `-FrameworkDependent` gives a faster
developer build that needs the .NET 10 Desktop Runtime; don't hand that one to testers.
The build ships only the Swift runtime DLLs that `OpWinBridge.dll` imports
(walked from its PE import table), not the whole toolchain. CI builds it, runs the
self-test with the toolchain removed from PATH, and screenshots the Quick Panel
(`.github/workflows/windows-shell.yml`).

## C interface (`Bridge/Sources/OpWinBridge/Bridge.swift`)
Every call returns UTF-8 JSON (`{"ok":true,...}` or `{"ok":false,"error":"..."}`)
that the caller frees with `op_string_free`.

| Function | Returns |
| --- | --- |
| `op_bridge_info()` | bridge version, contract version, storage (`sqlite`), store schema and SQLite versions |
| `op_open(dir)` | opens or creates the data folder (`%LOCALAPPDATA%\Sevo`) and its store: `path`, `schemaVersion`, `importedTasks` |
| `op_submit(text)` | the new task |
| `op_recent(limit)` | tasks, newest first |
| `op_decide(stepJson, toolJson)` | the safety engine's decision for one plan step |
| `op_configure(json)` | `{"skills": dir, "catalogue": file}`: where the builtin skill manifests and the model catalogue ship; returns how many of each |
| `op_task_start(json)` | `{"text", "folder"?}`: records the task and starts planning it in the task folder (default: the `taskFolder` setting); returns the run's state |
| `op_task_state(id)` | the run: `phase` (`loadingModel`, `planning`, `confirming`, `done`, `undone`), the confirmation `card` while confirming, the `outcome` (answer, steps, `canUndo`) when done, `undoText` |
| `op_task_answer(id, json)` | `{"approve": bool, "by": "click" or "keypress"}`. A card with `clickOnly` (Level 3) refuses a keypress |
| `op_task_undo(id, force)` | puts back what the task changed (files edited since are left unless `force`) |
| `op_setting_get(key)`, `op_setting_set(key, value)` | the shell's settings: `taskFolder`, `firstRunCompleted`, `updaterAutoCheck`, `updaterLastCheck` |
| `op_models()` | the catalogue's llama.cpp models: size, licence, source, `installed`, `isDefault`; `active` is the one a request would use |
| `op_runtime_check()` | loads llama.cpp's backends without a model: devices, `gpu`, `ok` (a CPU backend is enough) |
| `op_network_state()`, `op_network_set_offline(on)`, `op_network_log(limit, filter)` | Offline (saved), running downloads, Network Activity (`all`, `blocked`, `failed`) |
| `op_model_download(id, licenceAccepted)`, `op_model_cancel(id)` | downloads a catalogue model through the gate (licence accepted first, resumable, SHA-256 checked) |
| `op_updater_check(url, purpose)` | whether the updater may fetch `url` now (the gate's policy: Offline, HTTPS, `github.com`/`githubusercontent.com`); refusals are logged |
| `op_updater_log(json)` | `{"purpose","url","outcome","detail","durationMs"}`: logs what WinSparkle did |

### Tasks (bridge 0.3)
A request runs the same way as on the Mac (`OpAgent.TaskSession`): skill patterns and the
calculator first, otherwise the planner model; every step goes through the safety engine and
`StepExecutor`, receipts go to `op.sqlite`, and the journal (`%LOCALAPPDATA%\Sevo\Journal`) backs
Undo. The C interface is synchronous, so the shell polls `op_task_state` while a run is going.
The shell only draws the card and reports how the user answered; the gesture rule is checked in
Swift. `file.trash` moves items to `%LOCALAPPDATA%\Sevo\Trash` (not `%TEMP%`, which Storage Sense
may empty before an Undo); the Recycle Bin is a follow-up. The builtin skills ship in `skills\`
and PDFium (`pdf.readText`) as `pdfium.dll`, next to the exe. 

### The planner model (bridge 0.4)
Windows runs the planner through **llama.cpp**, the same release (`b13024`) the Mac uses, from
its official `win-vulkan-x64` build: `llama.dll`, `ggml.dll`, `ggml-base.dll`, one CPU backend per
instruction set (ggml picks the best for the processor at run time), the Vulkan GPU backend
(used when a Vulkan driver is installed, which current AMD, Intel and NVIDIA drivers include) and
`libomp.dll`. `scripts/fetch_llama_windows.py` downloads it with pinned SHA-256s, takes the headers
from the same release's xcframework, and makes the import libraries the Swift linker needs from
the DLLs' export tables (`llvm-lib`, `llvm-dlltool` or Visual Studio's `lib.exe`). `build.ps1` runs
it when `vendor\llama\win-x64` is missing. MLX is Mac-only, so Windows uses the catalogue's GGUF
models (`models.v0.json` ships next to the exe); the first GGUF entry, Qwen3.5-4B Q4_K_M, is the
default. `ModelHost` loads it on the first request that needs it and unloads it after 10 minutes,
like the Mac. Models live in `%LOCALAPPDATA%\Sevo\Models\<id>\`, the Mac's layout.

### Updates (bridge 0.8)
Off in the portable zip (2026-12-12): WinSparkle updates by running an installer, so the zip
has no `updater.json`; users replace the folder instead. The machinery stays for later. Builds
with `updater.json` update with **WinSparkle 0.9.4** (owner's decision, 9 Dec 2026), the Windows
counterpart of the Mac's Sparkle. `scripts/fetch_winsparkle.py` downloads the official release
(SHA-256 pinned) and `build.ps1` copies `WinSparkle.dll` next to the exe; `package.ps1` writes
`updater.json` (feed, EdDSA public key, version), and only builds with that file have an updater.
WinSparkle opens its own connections, the one approved exception on Windows to "network only through
OpNetwork" (`docs/network-boundary.md`), and only `Shell/Updater.cs` may load it
(`scripts/network_lint.sh`). Its automatic checks are off: Sevo starts each check, asks
`op_updater_check` first (so Offline stops it), and logs each check and each downloaded installer in
Network Activity. Daily checks start only after the user agrees, asked once on the second launch;
Settings and the tray ("Check for Updates…") offer the rest. The feed (`appcast-windows.xml`) is signed
with the Mac's Sparkle EdDSA key by `scripts/make_appcast_windows.py` and served from the fixed
`updates` release; the installer runs silently with `/UPDATE=1` and starts Sevo again.

## Not yet
- One frosted plate instead of the Mac's separate glass pill and list: a WinUI
  window can't be cut into separate translucent shapes without extra libraries.
- Code signing (the zip is built unsigned until SignPath is set up), automatic updates for the
  zip, and MSIX.

## Download (portable zip)
`pwsh Apps/OpWin/scripts/package.ps1 -Version 0.1.0` builds `out/release/Sevo-0.1.0-x64.zip`:
the self-contained app with SmolLM3-3B in `Sevo\Models`. Unzip and run `Sevo\OpWin.exe`;
nothing to install (decided 2026-12-12, no installer). CI unzips it and self-tests it with no
.NET or Swift on PATH (`.github/workflows/release-windows.yml`). Runbook, signing options and
owner to-dos: `docs/release/windows-alpha.md`.
