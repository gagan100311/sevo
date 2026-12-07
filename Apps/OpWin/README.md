# OpWin: the Windows shell

The Windows edition's desktop shell. A thin **C# WinUI 3** app (`Shell/`) shows the
UI; everything else (tasks, storage, the safety engine) is the shared Swift core,
loaded as **`OpWinBridge.dll`** (`Bridge/`) through a small C interface. The shell
never decides anything itself, so AGENTS.md rule 1 holds on Windows too.

Chosen by the owner on 7 December 2026 over all-Swift WinUI bindings (swift-winui
stopped linking after Swift 6.1) and plain Win32.

## What it does (M0)
- App icon (graphite tile, coral ring and check, same artwork as the Mac app) on the exe,
  installer, notification area and windows: `Shell/Assets/AppIcon.ico`, made by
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
- `--self-test [report.json]` checks the core without UI; `--measure-open N`
  prints warm-open latency as JSON, same shape as `OpMac --measure-open`.

## Build
The shell references only the Windows App SDK WinUI, Foundation and Base packages
(not the metapackage with its AI, ML and Widgets runtimes).

Needs the Swift 6.2+ toolchain for Windows and the .NET 10 SDK. Clone the repo
into a folder named `sevo` (SwiftPM path dependencies use the folder name).

```powershell
pwsh Apps/OpWin/scripts/build.ps1          # Release, x64, runs bridge tests
Apps/OpWin/out/x64/OpWin.exe --self-test
Apps/OpWin/out/x64/OpWin.exe               # tray icon appears; press Ctrl+Alt+Space
```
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

## Not yet
- One frosted plate instead of the Mac's separate glass pill and list: a WinUI
  window can't be cut into separate translucent shapes without extra libraries.
- Network Activity, offline switch, Settings and the model downloader (OpNetwork
  is not in the bridge yet). Code signing (the installer is built unsigned until a route is
  chosen), automatic updates and MSIX.

## Installer
`pwsh Apps/OpWin/scripts/package.ps1 -Version 0.1.0` builds a self-contained, per-user
Inno Setup installer that shows the end-user terms (`Packaging/TERMS.txt`) before
installing. CI builds, installs, self-tests and uninstalls it
(`.github/workflows/release-windows.yml`). Runbook, signing options and owner to-dos:
`docs/release/windows-alpha.md`.
