# Windows alpha packaging: portable zip, end-user terms, signing

Plan and runbook for the Windows edition (`Apps/OpWin`). Status: Windows ships as a portable
zip (decided by Gagan 2026-12-12: no installer), built and tested in CI (unzipped, self-test run
from it with no .NET or Swift on PATH), unsigned. Signing
needs one of the options below, and the end-user terms need the owner's review.

## What ships

| Piece | How | Where |
| --- | --- | --- |
| App | WinUI 3 shell plus the Swift core DLL, published **self-contained** and trimmed (unused .NET and Windows SDK projection code removed; English-only resources): the .NET 10 runtime, the Windows App SDK runtime (WinUI, Foundation, Base) and the Swift runtime DLLs sit next to `OpWin.exe`, so users install nothing else | `scripts/build.ps1` (self-contained by default) |
| Download | **Portable zip** `Sevo-X.Y.Z-x64.zip` (decided 2026-12-12: no installer needed): unzip anywhere and run `Sevo\OpWin.exe`; nothing to install. It carries every runtime and SmolLM3-3B (GGUF Q4_K_M, 1.9 GB, Apache-2.0) in `Sevo\Models`, so Sevo works with nothing to download (the largest pinned model under GitHub's 2 GiB release-file cap); Qwen3.5-4B stays a one-click download. No updater in the zip. CI unzips it and runs the self-test with no .NET or Swift on PATH | `package.ps1 -Step portable`, `BundledModel` in `Packaging/release.psd1`, `scripts/fetch_bundled_model.py` |
| End-user terms | `TERMS.txt` in the zip, shown first in About and Acknowledgements; the release notes say using the app means accepting them | `Packaging/TERMS.txt` |
| Notices | `LICENSE`, `THIRD_PARTY_NOTICES.md` and the .NET runtime's `DOTNET_THIRD_PARTY_NOTICES.txt` next to the exe | `scripts/package.ps1` |
| Inventory | `files.txt` lists every shipped file with its size and signer, kept with each CI run | `scripts/package.ps1` |
| Icon | The Mac app's artwork (chosen 7 Dec 2026) as a multi-size `.ico` (16 to 256 px): embedded in `OpWin.exe`, used for the tray and window title bars | `Shell/Assets/AppIcon.ico`, `Packaging/icon/make_icon.py` |
| Settings | App name, publisher, minimum Windows, bundled model | `Packaging/release.psd1` |
| CI | Tag `win-vX.Y.Z` builds and uploads a **draft** GitHub release. Manual runs keep the unzipped folder as an artifact. PRs that touch packaging get an unsigned dry run | `.github/workflows/release-windows.yml` |

| Updates | None in the zip for now: download the new zip and replace the folder (data in `%LOCALAPPDATA%\Sevo` is kept). The WinSparkle updater (`Shell/Updater.cs`) stays in the code but is off without `updater.json`, because it updates by running an installer | `Shell/Updater.cs` |

Not yet: ARM64 zip (the build supports it; CI builds x64 only), MSIX for the Microsoft Store.

## End-user terms (owner to review)

`Packaging/TERMS.txt` is a short plain-English draft, not legal advice. It does four things:
1. Keeps MPL 2.0 as the licence for our code, and says nothing in the terms narrows it.
2. Points to `THIRD_PARTY_NOTICES.md` for everyone else's components.
3. Gives the protection Microsoft's terms ask for (Windows App SDK section 3(b), and the
   same Distributable Code condition in the Visual Studio and Windows SDK terms): use only as
   part of the app, no reverse engineering except where law allows, keep notices, no
   separate redistribution, "as is" with no Microsoft warranty or support, US$5 damages cap,
   export laws, and a note that those components may send Windows diagnostic data to
   Microsoft. It also says the app is not made or endorsed by Microsoft (section 3(c)).
4. Our own "as is" (pointing to MPL sections 6 and 7), models under their own licences, and
   a consumer-law savings line.

The WebView2 loader is BSD-3-Clause and the .NET runtime and C#/WinRT are MIT, so they are
covered by the notices, not by the Microsoft clause.

Before a public release, have someone qualified read it, especially if you sell or charge
for anything later or distribute in the EU or UK, where consumer law limits what "as is"
can exclude. `{{APP_NAME}}` and `{{PUBLISHER}}` are filled from `release.psd1`; set
`Publisher` to your name, or to the name on the signing certificate.

## Signing: options and costs (December 2026)

Unsigned builds install, but Windows SmartScreen shows "Windows protected your PC" and the
user must choose More info > Run anyway. Fine for private testing, not for the alpha.

| Option | Cost | Fits Sevo? |
| --- | --- | --- |
| **SignPath Foundation** (recommended once the repo is public) | Free for open-source projects | Needs a public repo under an OSI licence (MPL 2.0 is), builds on GitHub-hosted runners, MFA for the team and a short code-signing policy page. The certificate is issued to "SignPath Foundation", so that is the publisher Windows shows. Already wired into the workflow |
| **Certum Open Source Code Signing** (fallback) | About €49 for the certificate (shop.certum.eu, Dec 2026) | Works for a private repo; issued to you by name, prefixed "Open Source Developer". The key lives in Certum's cloud (SimplySign), which needs a phone code to unlock, so it can't run unattended on GitHub runners. Sign on a Windows machine you control (the NAS Windows VM) with `OP_SIGN_MODE=store` |
| Microsoft Artifact Signing (was Trusted Signing) | About $10 a month (Basic) | Public certificates for individuals only in the US and Canada; organisations also in the EU and UK. Not available to an individual in India |
| Commercial OV certificate (Sectigo, SSL.com, DigiCert) | Roughly $200 to $400 a year, plus a token or cloud key | Works, costs more than Certum, no SmartScreen advantage |
| EV certificate | $300 to $600 a year | No longer skips SmartScreen warnings (Microsoft changed this in 2024). Not worth it |
| Microsoft Store (MSIX) | Free for individual developers | Microsoft signs Store packages. Needs an MSIX build and Store review; a possible second channel later |

Every new certificate starts with no SmartScreen reputation; the warning fades as signed
downloads build it up.

### Applying to SignPath Foundation (owner steps, December 2026)
SignPath Foundation's terms (signpath.org/terms) ask for these before and during the application:

**Before applying**
1. **A released Windows build.** The terms say the project "must already be released in the
   form to be signed". Publish the unsigned alpha first: tag `win-v0.1.0`, let
   `release-windows.yml` build the draft release, then publish it as a pre-release with the
   SmartScreen note from the tester guide.
2. **Code signing policy page.** Finish [code-signing-policy.md](code-signing-policy.md): fill in
   the team table, then link it from the README and the release notes with the words
   "Code signing policy".
3. **Multi-factor authentication** on your GitHub account (and later on SignPath) for everyone
   who can push or approve.
4. **Privacy.** The policy page states that Sevo sends nothing unless the user asks, and lists
   model downloads, web lookup and update checks. Update checks are daily only after the user
   agrees (asked once), have an off switch in Settings, and are blocked by Offline.
5. **Uninstall.** Quit Sevo and delete its folder (portable zip), documented on the tester page.
6. Optional but common: a `CODE_OF_CONDUCT.md` (Contributor Covenant).

**The application** (signpath.org > Apply), in English:
- Repository URL: `https://github.com/gagan100311/sevo`
- Licence: MPL-2.0 (the `LICENSE` file)
- Download URL: the releases page
- Description: what Sevo does, that the Windows zip is built by GitHub Actions from this
  repository, and which files are signed (`OpWin.exe`, `OpWin.dll`, `OpWinBridge.dll`)

**Risks to know about.** The terms ask for "no proprietary or non-open-source components". The
Windows app ships Microsoft's Windows App SDK, .NET and Visual C++ runtimes (redistributables
signed by Microsoft). The Visual C++ runtime counts as a system library under the terms' GPLv3
wording. The Windows App SDK is less clear. If SignPath declines because of it, the fallback is
Certum Open Source Code Signing (about €49, below). The terms also require that only our own
binaries are signed (third-party DLLs ship as their projects release them, already the case) and
that signed files carry fixed metadata: product name "Sevo" and the release version.

**After approval**
1. In SignPath, create project slug `sevo` (any), artifact configuration `app` from
   `Apps/OpWin/Packaging/signpath/app.xml`, and signing
   policies `test-signing` and `release-signing`. Link the GitHub repo as a trusted build system.
2. In GitHub: secret `SIGNPATH_API_TOKEN`; repository variables `SIGNPATH_ORGANIZATION_ID`
   and `SIGNPATH_PROJECT_SLUG` (optional `SIGNPATH_SIGNING_POLICY` to override).
3. Run the workflow by hand. SignPath signs `OpWin.exe`, `OpWin.dll` and `OpWinBridge.dll`
   before they go into the zip.

### Signing with a certificate you hold
- PFX file (rare now, but works for a test certificate): GitHub secrets
  `WINDOWS_SIGN_PFX_BASE64` (`[Convert]::ToBase64String([IO.File]::ReadAllBytes("cert.pfx"))`)
  and `WINDOWS_SIGN_PFX_PASSWORD`. The workflow then signs the app's own binaries.
- Certum SimplySign or a USB token, on your own Windows machine:
  ```powershell
  $env:OP_SIGN_MODE = "store"; $env:OP_SIGN_THUMBPRINT = "<certificate thumbprint>"
  pwsh Apps/OpWin/scripts/package.ps1 -Version 0.1.0
  ```

Tester-facing setup (including the SmartScreen steps) and removal: [docs/testers/windows.md](../testers/windows.md).

## Release flow
1. Merge to `main`.
2. `git tag win-v0.1.0 && git push origin win-v0.1.0`.
3. The workflow builds the self-contained app, signs it if signing is set up, builds
   `Sevo-0.1.0-x64.zip` with the bundled model, unzips it, runs `OpWin.exe --self-test` from
   it with no .NET or Swift on PATH, and creates a draft release with the zip and
   `SHA256SUMS.txt`. Unsigned drafts say so in their notes.
4. Unzip the draft's zip on a real Windows PC and run the smoke test below.
5. Publish the draft.

Local build (Windows with Swift 6.2+ and the .NET 10 SDK):
```powershell
pwsh Apps/OpWin/scripts/package.ps1 -Version 0.1.0          # out\release\Sevo-0.1.0-x64.zip
```

## Smoke test on a real PC
- Unzip, run `Sevo\OpWin.exe`: no prompt to install .NET or anything else; Ctrl+Alt+Space opens the Quick Panel.
- The welcome window says the model is ready; a task plans with SmolLM3-3B without a download.
- Tray > About and Acknowledgements starts with the terms.
- Quit and delete the folder: `%LOCALAPPDATA%\Sevo` (tasks, settings) is still there.

## Owner to-do
- Read and approve `Packaging/TERMS.txt`, and set `Publisher` in `release.psd1`.
- Pick the signing route (recommended: unsigned for private testing, SignPath once public,
  Certum as the fallback).
