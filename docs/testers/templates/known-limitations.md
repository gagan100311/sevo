# Known limitations

This is an alpha. These are known and do not need a report, unless you see something worse
than described.

## Both platforms

- **The name is not final.** "{{APP_NAME}}" is a working name and may change in a later build.
- **Voice input** is not available yet (the microphone in the Quick Panel does nothing).
- **The Quick Panel's scope list** (Applications, Files, Actions, Clipboard) only changes the
  placeholder text for now.
- **No app control.** {{APP_NAME}} works on files and PDFs. It does not yet operate other apps,
  email, calendars or browsers.

## Mac

- **One task folder at a time.** Tasks see only that folder, up to 200 files two levels deep.
  A file further down can still be named in the request, but the planner will not find it on
  its own.
- **The model can get things wrong.** It may misread a request, pick the wrong file, or answer
  that it is not sure. Wrong answers with no unconfirmed change are expected at this stage;
  please still tell us about the ones that surprise you.
- **Tasks are limited to files and PDFs**: read, rename, move, copy, move to the Trash, create
  folders and text files, overwrite text files, zip, search, find duplicates, and merge, split,
  rotate and read PDFs. Scanned PDFs without a text layer read as empty.
- **Undo is only on the latest result.** After you start a new task, the earlier task's Undo
  button is gone. Files it moved to the Trash can still be put back from the Finder Trash.
- **Windows can open behind other apps.** On some Macs the Task window or Settings opens behind
  the app you were using. Use Mission Control (F3 or a three-finger swipe up) to find it. A fix
  is on the way.
- **Option+Space** cannot be changed yet. If another app already uses it, open the Quick Panel
  from the menu bar.
- **First task after a pause is slower**: the model loads on the first task and unloads after
  10 minutes without one.
- **Intel Macs and macOS 15 or earlier** are not supported.

## Windows

- **Preview only**: no model, tasks, file changes, Network Activity, Offline switch, Settings
  or model downloads yet. Requests are saved but not carried out.
- **Unsigned**: SmartScreen and your browser warn before running Setup (see
  [Windows](windows.md#getting-past-the-unsigned-build-warnings)).
- **No automatic updates.** Run the new Setup to update.
- **x64 only.** ARM PCs are not supported yet.
- The Quick Panel is one frosted surface rather than the Mac's separate glass shapes.
