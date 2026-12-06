# App Store sandbox feasibility probe (M0)

Checks the PRD capability matrix against a real sandbox: Accessibility, event posting, background work and login items, clipboard, file access without a picker, model download, Apple Foundation Models, and (with `--interactive`) user-selected folder access via a security-scoped bookmark.

Run on a Mac with macOS 26 and Xcode:

```sh
spikes/appstore-sandbox/build.sh --interactive
```

Results land in `spikes/appstore-sandbox/results/`. Ad-hoc signing is enough for the sandbox to apply; App Review behaviour (guideline 2.4.5 and similar) is not tested here and is noted in the report.
