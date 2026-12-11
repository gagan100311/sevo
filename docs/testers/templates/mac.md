# {{APP_NAME}} on a Mac

## Requirements

- A Mac with Apple Silicon (M1 or later). Intel Macs are not supported.
- macOS 26 or later.
- About 4 GB of free disk space: {{MODEL_SIZE}} for the model plus the app.
- A network connection for the one-time model download. After that, tasks run offline.

## Install

1. Download the DMG from the release page you were sent.
2. Open the DMG and drag **{{APP_NAME}}** onto the **Applications** folder.
3. Eject the DMG, then open {{APP_NAME}} from Applications.

{{APP_NAME}} is a menu bar app: it has no Dock icon. Look for the shield with a check mark in
the menu bar, near the clock. Every window and setting is in that menu.

Release builds are signed and notarised by Apple, so macOS opens them without a warning.

### If macOS says it cannot verify the app

Some early test builds are not notarised. macOS then refuses to open them the first time. To
open one anyway:

1. Try to open {{APP_NAME}} once and choose **Done** in the warning.
2. Open **System Settings > Privacy & Security** and scroll to **Security**.
3. Next to the message about {{APP_NAME}}, choose **Open Anyway**, then confirm with your password
   or Touch ID.

Do this only for a build you received directly from us.

## First run: download the model

The first time {{APP_NAME}} opens, a **Welcome to {{APP_NAME}}** window appears.

1. Under **Download the model**, choose **Download…**. The dialog shows the model
   ({{MODEL_NAME}}), its licence (Apache 2.0), where it comes from (Hugging Face, at a fixed
   revision) and its size ({{MODEL_SIZE}}).
2. Choose **Accept Licence and Download**. A progress bar shows the download. Every file is
   checked against a fingerprint (SHA-256) stored in the app before it is used.
3. When it says **Downloaded and verified**, choose **Done**.

You can close the window and carry on while it downloads. If you skip this step, calculations,
dates and unit conversions still work in the Quick Panel, but tasks need the model. You can
download it later in **Settings > Models**, or reopen the welcome window from the menu with
**Set Up {{APP_NAME}}…**.

If Offline is on, the download is blocked and the window offers **Turn Off Offline**.

The model is loaded the first time a task needs it, which takes a few seconds, and unloaded
after 10 minutes without a task to free memory.

## Permissions

This alpha asks for no special permissions. The Option+Space shortcut works without
Accessibility access.

macOS may ask once whether {{APP_NAME}} can access a protected folder, such as Documents,
Desktop or Downloads, when a task first looks inside it. Allow it if that folder is your task
folder. You can change this later in **System Settings > Privacy & Security > Files and
Folders**.

Later versions that control other apps will ask for Accessibility access. This alpha does not.

## The Quick Panel

Press **Option+Space** anywhere to open the Quick Panel, or choose **Open Quick Panel** from
the menu. Type a request and press **Return**. Press **Esc** to close it.

- **Calculations, dates, percentages, unit conversions and loan payments** are answered in the
  panel straight away, without the model. For example "18% of 4250" or "days until 25 Dec".
- **Questions**, if you have turned on web lookup, are looked up and answered in the panel with
  their sources. See [Privacy and network](privacy.md).
- **Everything else** becomes a task: the panel closes and the **Task** window opens.

If another app already uses Option+Space, the shortcut does not register. Use the menu instead,
and tell us which app it was.

## The task folder

{{APP_NAME}} plans and changes files only inside one folder, the task folder. It starts as your
Documents folder. Please change it to a test folder before your first task:

1. Make a new folder, for example `{{APP_NAME}} Test` in your home folder, and copy a few files
   into it: some PDFs, text files, images, a couple of duplicates.
2. Choose **Settings… > Tasks > Task folder > Change…** and pick that folder. You can also use
   **Change…** at the bottom of the Task window.

The planner sees the names and ages of up to 200 files, two folder levels deep. Hidden files
are left out. Nothing outside the task folder can be read or changed, even if a request or a
file asks for it.

## Running a task

Things to try (use file names from your test folder):

- "Merge a.pdf and b.pdf into combined.pdf"
- "Split report.pdf into pages 1-3 and 4-6"
- "Rotate scan.pdf by 90 degrees"
- "Move all the screenshots into a folder called Screenshots"
- "Rename notes.txt to meeting-notes.txt"
- "Find duplicate files"
- "Move files I haven't touched in 90 days to the Trash"
- "Zip the invoices folder"
- "What does contract.pdf say about the notice period?"

The Task window shows **Loading the model…**, then **Working on it…**, then either a
confirmation card or the result.

### Confirmation cards

Safe steps, such as reading a file or creating a new one, run without asking. Before a step
that changes or removes files, a card shows:

- what will happen, for example **Move to Trash?**
- the files involved (the first five, then a count),
- the consequences, and whether you can undo it.

Choose **Confirm** to go ahead or **Cancel** to stop that step. Nothing changes until you
confirm.

If part of the request came from a file's contents rather than from you, the card says so in
orange, for example "Part of this came from content {{APP_NAME}} read (notes.txt), not from you."
Read it carefully before you confirm: this is how {{APP_NAME}} protects you from instructions
hidden in documents.

For the most serious actions the card says **This can't be undone.** and needs a click on
**Confirm**: the Return key does not confirm it.

The model only proposes steps. A separate safety engine decides which steps need a card, from
facts about each tool, and the model cannot change that.

### Result and Undo

When the task finishes, the result card lists each step: done, cancelled, not allowed or
failed, with the reason. If any change can be reversed, **Undo** puts it back:

- Moves and renames are moved back.
- Files sent to the Trash are restored from the Trash.
- Files that the task overwrote get their earlier content back.
- New files that the task created are removed.
- A file that was changed again after the task is left as it is, and the result says which.
  The same applies to a file you have since removed from the Trash.

Undo is offered for the most recent task while its result is on screen. **Last Task** in the
menu brings that result back if you closed the window. Files that a task moved
to the Trash also stay in the Finder Trash, so you can still put them back from there later.

**Task Workspace** in the menu lists your recent requests.

## Settings

Open **Settings…** from the menu.

| Section | What it holds |
| --- | --- |
| General | **Open at login** (off until you turn it on) |
| Quick Panel | The shortcut (Option+Space) and the last open time |
| Tasks | The task folder and which model plans tasks |
| Network | **Offline**, and a button for Network Activity |
| Web lookup | Providers you can turn on (all off to start) |
| Models | Download other models. {{MODEL_NAME}} is the default |
| Privacy | Telemetry (none) and where the local store is |
| Updates | Your version (put it in bug reports), automatic checks, **Check for Updates…** |

## Updates

Release builds can check for updates. The first time, {{APP_NAME}} asks whether to check
automatically. Checks happen at most once a day, send no information about your Mac, are
blocked while Offline is on and appear in Network Activity. Each update is signed, and the app
refuses one that is not. You can also choose **Check for Updates…** in the menu or in
Settings > Updates.

## Uninstall

1. If you turned on **Open at login**, turn it off in **Settings > General**.
2. Choose **Quit** from the menu.
3. Drag **{{APP_NAME}}** from Applications to the Trash.
4. To remove your data too, open Finder, choose **Go > Go to Folder…**, and delete each of
   these if it exists:
   - `{{MAC_DATA_DIR}}`: your task history, settings, the Network
     Activity log, the undo journal and the downloaded models (about {{MODEL_SIZE}} or more)
   - `~/Library/Preferences/{{BUNDLE_ID}}.plist`: update settings
   - `~/Library/Caches/{{BUNDLE_ID}}`
   - `~/Library/HTTPStorages/{{BUNDLE_ID}}`
5. If macOS asked about folder access, you can remove {{APP_NAME}} from **System Settings >
   Privacy & Security > Files and Folders**.

Builds from before the rename to {{APP_NAME}} kept their data in
`~/Library/Application Support/{{LEGACY_DATA_NAME}}`. The first launch of a {{APP_NAME}} build moves it. If you
uninstall without ever opening a {{APP_NAME}} build, delete that old folder too.

Deleting the Application Support folder removes the undo journal, so Undo is no longer
possible. Files that {{APP_NAME}} moved to the Trash stay in the Trash until you empty it. Your
own files in the task folder are never removed by uninstalling.
