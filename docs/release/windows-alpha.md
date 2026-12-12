# Windows alpha packaging: installer, end-user terms, signing

Plan and runbook for the Windows edition (`Apps/OpWin`). Status: the installer is built and
tested in CI (install, self-test from the installed copy, uninstall), unsigned. Signing
needs one of the options below, and the end-user terms need the owner's review.

## What ships

| Piece | How | Where |
| --- | --- | --- |
| App | WinUI 3 shell plus the Swift core DLL, published **self-contained** and trimmed (unused .NET and Windows SDK projection code removed; English-only resources): the .NET 10 runtime, the Windows App SDK runtime (WinUI, Foundation, Base) and the Swift runtime DLLs sit next to `OpWin.exe`, so users install nothing else | `scripts/build.ps1` (self-contained by default) |
| Download | **Portable zip** `Sevo-X.Y.Z-x64.zip` (decided 2026-12-12: no installer needed): unzip anywhere and run `Sevo\OpWin.exe`; nothing to install. It carries every runtime and SmolLM3-3B (GGUF Q4_K_M, 1.9 GB, Apache-2.0) in `Sevo\Models`, so Sevo works with nothing to download (the largest pinned model under GitHub's 2 GiB release-file cap); Qwen3.5-4B stays a one-click download. No updater in the zip. CI unzips it and runs the self-test with no .NET or Swift on PATH | `package.ps1 -Step portable`, `BundledModel` in `Packaging/release.psd1`, `scripts/fetch_bundled_model.py` |
| Installer | Inno Setup (6.3+ or 7) `Setup.exe`, x64, Windows 10 2004 or later. Per-user install to `%LOCALAPPDATA%\Programs\Sevo`, no administrator prompt. Start menu shortcut; desktop shortcut and "start when I sign in" are opt-in. Asks to quit a running copy first | `Packaging/OpWin.iss` |
| End-user terms | Shown on the installer's licence page and must be accepted before anything installs. Also installed as `TERMS.txt` and shown first in About and Acknowledgements | `Packaging/TERMS.txt` |
| Notices | `LICENSE`, `THIRD_PARTY_NOTICES.md` and the .NET runtime's `DOTNET_THIRD_PARTY_NOTICES.txt` next to the exe | `scripts/package.ps1` |
| Uninstall | Apps > Installed apps, per user. Removes the app folder and the sign-in entry; keeps the user's data in `%LOCALAPPDATA%\Sevo` (tasks, settings, downloaded models) | Inno Setup |
| Inventory | `files.txt` lists every shipped file with its size and signer, kept with each CI run | `scripts/package.ps1` |
| Icon | The Mac app's artwork (chosen 7 Dec 2026) as a multi-size `.ico` (16 to 256 px): embedded in `OpWin.exe`, used for Setup, the tray and window title bars | `Shell/Assets/AppIcon.ico`, `Packaging/icon/make_icon.py` |
| Settings | App name, publisher, the fixed upgrade id (AppId), minimum Windows | `Packaging/release.psd1` |
| CI | Tag `win-vX.Y.Z` builds and uploads a **draft** GitHub release. Manual runs keep the files as an artifact. PRs that touch packaging get an unsigned dry run | `.github/workflows/release-windows.yml` |

| Updates | WinSparkle 0.9.4 reads `appcast-windows.xml` from the fixed `updates` release, checks the installer's EdDSA signature (the Mac's Sparkle key) and runs it silently with `/UPDATE=1`, which starts Sevo again. A `win-v` tag attaches a signed feed to the draft; after publishing the release, run **Actions > Publish update** with the tag to make it live (re-run with an older tag to roll back). Needs the `SPARKLE_ED_PRIVATE_KEY` secret (already added for the Mac) | `Shell/Updater.cs`, `scripts/make_appcast_windows.py`, `.github/workflows/publish-update.yml` |

Not yet: ARM64 installer (the build supports it; CI builds x64 only), MSIX for the Microsoft Store.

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
5. **Uninstall.** Already provided (Installed apps), and documented on the policy page.
6. Optional but common: a `CODE_OF_CONDUCT.md` (Contributor Covenant).

**The application** (signpath.org > Apply), in English:
- Repository URL: `https://github.com/gagan100311/sevo`
- Licence: MPL-2.0 (the `LICENSE` file)
- Download URL: the releases page
- Description: what Sevo does, that the Windows installer is built by GitHub Actions from this
  repository, and which files are signed (`OpWin.exe`, `OpWin.dll`, `OpWinBridge.dll`, then `Setup.exe`)

**Risks to know about.** The terms ask for "no proprietary or non-open-source components". The
Windows app ships Microsoft's Windows App SDK, .NET and Visual C++ runtimes (redistributables
signed by Microsoft). The Visual C++ runtime counts as a system library under the terms' GPLv3
wording. The Windows App SDK is less clear. If SignPath declines because of it, the fallback is
Certum Open Source Code Signing (about €49, below). The terms also require that only our own
binaries are signed (third-party DLLs ship as their projects release them, already the case) and
that signed files carry fixed metadata: product name "Sevo" and the release version.

**After approval**
1. In SignPath, create project slug `sevo` (any), artifact configurations `app` and
   `installer` from `Apps/OpWin/Packaging/signpath/app.xml` and `installer.xml`, and signing
   policies `test-signing` and `release-signing`. Link the GitHub repo as a trusted build system.
2. In GitHub: secret `SIGNPATH_API_TOKEN`; repository variables `SIGNPATH_ORGANIZATION_ID`
   and `SIGNPATH_PROJECT_SLUG` (optional `SIGNPATH_SIGNING_POLICY` to override).
3. Run the workflow by hand. SignPath signs `OpWin.exe`, `OpWin.dll` and `OpWinBridge.dll`,
   then `Setup.exe`. The uninstaller inside it stays unsigned on this route (Inno Setup
   signs it only with a local signing tool).

### Signing with a certificate you hold
- PFX file (rare now, but works for a test certificate): GitHub secrets
  `WINDOWS_SIGN_PFX_BASE64` (`[Convert]::ToBase64String([IO.File]::ReadAllBytes("cert.pfx"))`)
  and `WINDOWS_SIGN_PFX_PASSWORD`. The workflow then signs the app, `Setup.exe` and the uninstaller.
- Certum SimplySign or a USB token, on your own Windows machine:
  ```powershell
  $env:OP_SIGN_MODE = "store"; $env:OP_SIGN_THUMBPRINT = "<certificate thumbprint>"
  pwsh Apps/OpWin/scripts/package.ps1 -Version 0.1.0
  ```

Tester-facing install (including the SmartScreen steps) and uninstall: [docs/testers/windows.md](../testers/windows.md).

## Release flow
1. Merge to `main`.
2. `git tag win-v0.1.0 && git push origin win-v0.1.0`.
3. The workflow builds the self-contained app, signs it if signing is set up, builds
   `Sevo-Setup-0.1.0-x64.exe`, installs it silently, runs `OpWin.exe --self-test` from the
   installed copy with no .NET or Swift on PATH, uninstalls, and creates a draft release
   with the installer and `SHA256SUMS.txt`. Unsigned drafts say so in their notes.
4. Install from the draft on a real Windows PC and run the smoke test below.
5. Publish the draft.

Local build (Windows with Swift 6.2+, .NET 10 SDK and Inno Setup):
```powershell
pwsh Apps/OpWin/scripts/package.ps1 -Version 0.1.0          # out\release\Sevo-Setup-0.1.0-x64.exe
```

## Smoke test on a real PC
- Setup shows the terms first; "I do not accept" stops the install.
- No administrator prompt; Start menu has the app; Ctrl+Alt+Space opens the Quick Panel.
- Tray > About and Acknowledgements starts with the terms.
- Run Setup again over the installed copy while the app is running: it asks to close it.
- Uninstall from Installed apps: app folder gone, `%LOCALAPPDATA%\Sevo` still there.

## Owner to-do
- Read and approve `Packaging/TERMS.txt`, and set `Publisher` in `release.psd1`.
- Pick the signing route (recommended: unsigned for private testing, SignPath once public,
  Certum as the fallback).
