# {{APP_NAME}} on Windows

## What the Windows edition does

The Windows edition is a full alpha alongside the Mac. It shares the core with the Mac app:
the same planner model (through llama.cpp), the same safety engine, confirmation cards and
Undo, and the same network rules.

- The notification-area icon and its menu: Open Quick Panel, Last Task, Task Workspace, Network
  Activity, Settings…, Set Up {{APP_NAME}}…, About and Acknowledgements, Quit.
- **Ctrl+Alt+Space** opens the Quick Panel. (Alt+Space is taken by Windows itself.)
- Calculations, dates and unit conversions are answered straight away, without the model.
  Other requests become tasks in the **Task** window, planned by the model inside your task
  folder.

The model runs on your PC's processor, and on its graphics card when a Vulkan driver is
installed (current AMD, Intel and NVIDIA drivers include one). On a processor alone a task can take
30 to 60 seconds to plan. Please tell us how long tasks take on your PC and what it has inside.

## Requirements

- Windows 10 version 2004 or later, or Windows 11, on an x64 PC. ARM PCs are not supported yet.
- About 2.5 GB of disk space: the app and the model that comes with it. The larger default
  model, {{WIN_MODEL_NAME}}, needs {{WIN_MODEL_SIZE}} more if you download it.
- 8 GB of memory or more (the model uses about 3 to 4.5 GB while it is loaded).
- Nothing to install and no administrator rights: everything {{APP_NAME}} needs is in the zip.

## Get {{APP_NAME}}

1. Download `{{APP_NAME}}-<version>-x64.zip` from the release page you were sent (about 1.9 GB).
2. Right-click it, choose **Extract All…**, and extract it somewhere you keep apps, such as your
   Documents folder. Don't run it from inside the zip.
3. Open the **{{APP_NAME}}** folder and double-click **OpWin.exe**. Nothing installs: there is no
   setup, and no .NET or other runtime to download.

{{APP_NAME}} runs in the notification area, near the clock. If you do not see its icon, open the
arrow that shows hidden icons. To find it again later, pin **OpWin.exe** to Start or the taskbar
(right-click it > **Pin to Start**). The end-user terms are in `TERMS.txt` in the same folder and
at the top of **About and Acknowledgements**; using {{APP_NAME}} means you accept them.

### Getting past the unsigned-build warnings

Alpha builds are not yet code-signed, so Windows and your browser warn before running them.
This is expected for these builds. Do this only for a build you received directly from us.

**In the browser (Edge)**, a download may show "isn't commonly downloaded". Open the downloads
list, point at the file, choose **…** (More actions) > **Keep**, then **Show more** > **Keep
anyway**.

**When you open OpWin.exe**, Windows SmartScreen may show "Windows protected your PC":

1. Choose **More info**.
2. Check that the app name is **OpWin.exe** and the publisher says **Unknown publisher**.
3. Choose **Run anyway**.

If your PC is managed by an organisation, it may block unsigned apps entirely. Use a personal
PC or ask us for help.

To check the download, compare its SHA-256 with `SHA256SUMS.txt` on the release page. In
PowerShell: `Get-FileHash .\{{APP_NAME}}-<version>-x64.zip`.

## First run: the model is ready

The first time {{APP_NAME}} opens, a **Welcome to {{APP_NAME}}** window appears. {{APP_NAME}}
comes with a model, SmolLM3-3B (Apache 2.0), so tasks work straight away with nothing to
download; Settings > Models shows it as **Included with {{APP_NAME}}**.

For better results you can download the default model, {{WIN_MODEL_NAME}} ({{WIN_MODEL_SIZE}}):

1. Under **Your model is ready**, choose **Download…**. The dialog shows the model, its licence
   (Apache 2.0), where it comes from (Hugging Face, at a fixed revision) and its size.
2. Choose **Accept Licence and Download**. A progress bar shows the download. Every file is
   checked against a fingerprint (SHA-256) stored in the app before it is used. **Cancel** stops
   it; downloading again continues where it stopped. Once it says **Downloaded and verified**,
   {{APP_NAME}} uses it instead of the included model.

Choose **Done** whenever you like; you can download it later in **Settings > Models**, or reopen
the welcome window with **Set Up {{APP_NAME}}…**. If Offline is on, the download is blocked and
the window offers **Turn Off Offline**.

The model is loaded the first time a task needs it and unloaded after 10 minutes without a task.

## The task folder

{{APP_NAME}} plans and changes files only inside one folder, the task folder. It starts as your
Documents folder. Please change it to a test folder before your first task: make a folder such as
`{{APP_NAME}} Test`, copy a few PDFs, text files, images and a couple of duplicates into it, then
choose **Settings… > Tasks > Change…** (or **Change…** in the Task window) and pick it. Nothing
outside the task folder can be read or changed, even if a request or a file asks for it.

## Running a task

Try the same requests as on the Mac (see [Mac: running a task](mac.md#running-a-task)), for
example "Merge a.pdf and b.pdf into combined.pdf", "Move all the screenshots into a folder called
Screenshots", or "Move files I haven't touched in 90 days to the Trash". The Task window shows
**Loading the model…**, then **Working on it…**, then a confirmation card or the result.

- **Confirmation cards** work as on the Mac: nothing changes until you choose **Confirm**, and an
  orange line says when part of the request came from a file's contents rather than from you. For
  the most serious actions the card says **This can't be undone.** and needs a mouse click (or tap)
  on **Confirm**: the keyboard cannot confirm it.
- **Undo** on the result card puts back what the task changed. Items a task moves to the trash go
  to {{APP_NAME}}'s own Trash folder in `{{WIN_DATA_DIR}}\Trash` (not the Recycle Bin yet), so
  Undo can restore them. **Last Task** in the tray menu brings the result back if you closed the
  window.

## Settings

Open **Settings…** from the tray menu.

| Section | What it holds |
| --- | --- |
| Tasks | The task folder |
| Models | Download or cancel models. {{WIN_MODEL_NAME}} is the default |
| Network | **Offline**, and a button for Network Activity |
| Startup | **Start {{APP_NAME}} when I sign in** |
| Updates | Your version (put it in bug reports) |

## Updating

There is no automatic update in this build. To update, quit {{APP_NAME}} (tray menu > **Quit**),
download the new zip, extract it, and replace your **{{APP_NAME}}** folder with the new one. Your
saved requests, settings and downloaded models live in `{{WIN_DATA_DIR}}`, not in that folder, so
they are kept.

## Removing {{APP_NAME}}

1. If you turned on **Start {{APP_NAME}} when I sign in**, turn it off in Settings first.
2. Quit {{APP_NAME}} (tray menu > **Quit**) and delete the **{{APP_NAME}}** folder you extracted.

That removes the app and the model that came with it. Your data stays in `{{WIN_DATA_DIR}}`
(saved requests, settings, downloaded models). To remove that too, press Windows+R, type
`%LOCALAPPDATA%`, press Enter, and delete the **{{WIN_DATA_NAME}}** folder.

Builds from before the rename to {{APP_NAME}} kept their data in a **{{LEGACY_DATA_NAME}}** folder in the same
place. The first launch of a {{APP_NAME}} build moves it. If you never opened a {{APP_NAME}} build,
delete the old **{{LEGACY_DATA_NAME}}** folder too.

## Data and network on Windows

Your requests, settings and task receipts are stored in `{{WIN_DATA_DIR}}\{{STORE_FILE}}`, models
in `{{WIN_DATA_DIR}}\Models`, and Undo's journal and trash next to them. Nothing leaves the PC
unless you ask: the only requests {{APP_NAME}} makes are model downloads you start. Each goes through the same network gate as on the Mac, **Offline** in Settings
blocks them all, and **Network Activity** lists every one, blocked attempts included. Some Microsoft
components that the app is built on (the Windows App SDK) may send Windows diagnostic data to
Microsoft under your Windows privacy settings; the end-user terms say so too.
