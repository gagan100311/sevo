# Code signing policy

> **Draft, for the owner to complete before applying to SignPath Foundation.** Fill in the team
> section and remove this note. The README and the download page link here with the words
> "Code signing policy", as SignPath Foundation's terms require.

Free code signing provided by [SignPath.io](https://about.signpath.io), certificate by
[SignPath Foundation](https://signpath.org).

## What is signed

The program files we build from this repository for Windows releases of Sevo (the portable zip
`Sevo-<version>-x64.zip` on the [releases page](https://github.com/gagan100311/sevo/releases)):
`OpWin.exe`, `OpWin.dll` and `OpWinBridge.dll`.

Every signed file is built from the source in this repository by GitHub Actions
(`.github/workflows/release-windows.yml`) on GitHub-hosted runners. No file built on a personal
machine is signed through SignPath. Each release is approved by hand before it is signed.

Third-party files shipped next to the app keep their publishers' signatures, or ship unsigned
as their projects release them. We do not sign them as ours. They are listed, with their
licences, in [THIRD_PARTY_NOTICES.md](../../THIRD_PARTY_NOTICES.md): the Windows App SDK, the
.NET runtime and the Visual C++ runtime (signed by Microsoft); the Swift runtime; llama.cpp and
ggml; PDFium; the LLVM OpenMP runtime; and WinSparkle (the updater).

## Team and roles

| Role | Who | What they do |
| --- | --- | --- |
| Committers and reviewers | [Gagan](https://github.com/gagan100311) | Write and review changes; every change from outside the team is reviewed before merge |
| Approvers | [Gagan](https://github.com/gagan100311) | Approve each signing request in SignPath |

All team members use multi-factor authentication for GitHub and SignPath.

## Privacy

Sevo will not transfer any information to other networked systems unless the user asks it to.
It works on the user's PC with a local model. It reaches the network only for:

- **Model downloads**, when the user chooses Download in the first run or in Settings, from
  Hugging Face (`huggingface.co`). Hugging Face's privacy policy:
  <https://huggingface.co/privacy>.
- **Web lookup**, when the user asks a question that needs the web and approves the lookup.
- **Update checks**: once a day, only after the user agrees (asked once), to GitHub
  (`github.com`), which the user can turn off in Settings. Nothing about the user or their files
  is sent. GitHub's privacy statement: <https://docs.github.com/site-policy/privacy-policies/github-general-privacy-statement>.

Every request goes through one network gate, or for update checks, asks it first. The Offline switch blocks all of them, and
Network Activity lists each one. There is no telemetry. Details: [docs/network-boundary.md](../network-boundary.md).

## Uninstalling

Sevo is a portable folder with nothing installed: turn off "Start Sevo when I sign in" in
Settings if it is on, quit Sevo and delete the folder. The user's data stays in
`%LOCALAPPDATA%\Sevo` (tasks, settings, downloaded models), which the user can delete.
