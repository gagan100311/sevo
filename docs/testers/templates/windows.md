# {{APP_NAME}} on Windows

## What the Windows preview does

The Windows edition is an early preview of the app's shell. It shares the core with the Mac
app, but in this alpha it does much less:

- The notification-area icon and its menu: Open Quick Panel, Task Workspace, About and
  Acknowledgements, Quit.
- **Ctrl+Alt+Space** opens the Quick Panel. (Alt+Space is taken by Windows itself.)
- Requests you type are saved and listed in **Task Workspace**.

It does not yet download a model, answer questions, run tasks, change files, or use the
network. What we would like to hear about: installing, the shortcut, how the panel looks and
feels on your screen, and anything that crashes.

## Requirements

- Windows 10 version 2004 or later, or Windows 11, on an x64 PC. ARM PCs are not supported yet.
- About 150 MB of disk space.
- No administrator rights: the app installs for your account only.

## Install

1. Download `{{APP_NAME}}-Setup-<version>-x64.exe` from the release page you were sent.
2. Open it. Setup shows the end-user terms first; choose **I accept the agreement** to
   continue. Choosing not to accept stops the install.
3. Choose whether you want a desktop shortcut and whether to start {{APP_NAME}} when you sign
   in (both off unless you tick them), then finish.

{{APP_NAME}} installs to `%LOCALAPPDATA%\Programs\{{APP_NAME}}` and adds a Start menu entry.
It runs in the notification area, near the clock. If you do not see its icon, open the arrow
that shows hidden icons.

### Getting past the unsigned-build warnings

Alpha builds are not yet code-signed, so Windows and your browser warn before running them.
This is expected for these builds. Do this only for a build you received directly from us.

**In the browser (Edge)**, a download may show "isn't commonly downloaded". Open the downloads
list, point at the file, choose **…** (More actions) > **Keep**, then **Show more** > **Keep
anyway**.

**When you open Setup**, Windows SmartScreen may show "Windows protected your PC":

1. Choose **More info**.
2. Check that the app name is the Setup file you downloaded and the publisher says
   **Unknown publisher**.
3. Choose **Run anyway**.

If your PC is managed by an organisation, it may block unsigned apps entirely. Use a personal
PC or ask us for help.

To check the download, compare its SHA-256 with `SHA256SUMS.txt` on the release page. In
PowerShell: `Get-FileHash .\{{APP_NAME}}-Setup-<version>-x64.exe`.

## Updating

There are no automatic updates on Windows yet. Run the new Setup over the installed copy. If
{{APP_NAME}} is running, Setup asks to close it first. Your saved requests are kept.

## Uninstall

1. Open **Settings > Apps > Installed apps** (on Windows 10, **Settings > Apps > Apps &
   features**).
2. Find **{{APP_NAME}}**, choose **…** > **Uninstall**, and confirm.

This removes the app and the sign-in entry. It keeps your data in `{{WIN_DATA_DIR}}`
(saved requests and settings). To remove that too, press Windows+R, type
`%LOCALAPPDATA%`, press Enter, and delete the **{{WIN_DATA_NAME}}** folder.

Builds from before the rename to {{APP_NAME}} kept their data in a **{{LEGACY_DATA_NAME}}** folder in the same
place. The first launch of a {{APP_NAME}} build moves it. If you never opened a {{APP_NAME}} build,
delete the old **{{LEGACY_DATA_NAME}}** folder too.

## Data and network on Windows

Your requests are stored in `{{WIN_DATA_DIR}}\{{STORE_FILE}}` and never leave the PC.
The Windows preview contains no code of ours that opens a network connection. Some Microsoft
components that the app is built on (the Windows App SDK) may send Windows diagnostic data to
Microsoft under your Windows privacy settings; the end-user terms say so too.
