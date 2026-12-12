# Known limitations

This is an alpha. These are known and do not need a report, unless you see something worse
than described.

## Both platforms

- **Voice input is new and English only.** Hold the Quick Panel shortcut to talk (or click the
  microphone), after downloading a speech model in Settings > Voice. There is no wake word, and
  speaking over a reply doesn't stop it: press the shortcut, click or press Esc.
- **The Quick Panel's scope list** (Applications, Files, Actions, Clipboard) only changes the
  placeholder text for now.
- **No app control.** {{APP_NAME}} works on files and PDFs. It does not yet operate other apps,
  email, calendars or browsers.
- **Network model** (Settings > Network model): one server at a time, and it must keep replies
  to the format {{APP_NAME}} asks for, which the Test button checks. llama.cpp server and
  LM Studio do; Ollama may fail the test. There is no streaming, so a slow server shows "Working
  on it…" until the whole step is done (up to the wait time you set). If the server can't be
  reached, the task stops and offers to run on your own computer instead. On a Mac, allow
  {{APP_NAME}} under Privacy & Security > Local Network if macOS asks.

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
- **Option+Space** cannot be changed yet. If another app already uses it, open the Quick Panel
  from the menu bar.
- **First task after a pause is slower**: the model loads on the first task and unloads after
  10 minutes without one.
- **Intel Macs and macOS 15 or earlier** are not supported.

## Windows

- **Slow on a processor alone**: planning a task can take 30 to 60 seconds without a graphics
  card that has a Vulkan driver.
- **Trash**: items go to {{APP_NAME}}'s own Trash folder, not the Recycle Bin, so Undo can put them
  back. Empty it from `{{WIN_DATA_DIR}}\Trash` if you need the space.
- **No web lookup on Windows yet.**
- **Unsigned**: SmartScreen and your browser warn before running Setup (see
  [Windows](windows.md#getting-past-the-unsigned-build-warnings)).
- **Updates need the first published release**: until then, run the new Setup to update.
- **x64 only.** ARM PCs are not supported yet.
- The Quick Panel is one frosted surface rather than the Mac's separate glass shapes.
