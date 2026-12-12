# Mac alpha packaging: signing, notarisation, DMG, updates

Plan and runbook for the **direct-download** Mac edition (the App Store edition is decided at the alpha gate). Status: the pipeline is built and runs as an unsigned dry run in CI. A signed, notarised build needs the owner's Apple Developer account and the secrets listed below.

## What ships

| Piece | How | Where |
| --- | --- | --- |
| App bundle | `xcodebuild` release build of the OpMac package wrapped in `Sevo.app` (menu-bar agent, `LSUIElement`), Apple Silicon only, macOS 26+. `xcodebuild` is needed because `swift build` does not compile MLX's Metal shaders | `Apps/OpMac/scripts/make-app.sh` |
| Inference runtimes | MLX (mlx-swift, linked statically) with its Metal kernels in `Contents/Resources/mlx-swift_Cmlx.bundle/default.metallib`, where MLX looks first in an app; llama.cpp `b13024` as `Contents/Frameworks/llama.framework`, re-signed with our identity. `OpMac --check-runtimes` loads both without a model; `verify.sh` runs it | `make-app.sh`, `Sources/OpMac/RuntimeCheck.swift` |
| App icon | Coral palette (graphite `#1A1A1A`, coral `#EC6957`), original artwork: ring and check. Regenerate with `python3 -I Apps/OpMac/Packaging/icon/make_icon.py` (needs Pillow, a build-time tool only) | `Packaging/AppIcon.icns` |
| Code signing | Developer ID Application certificate, hardened runtime, secure timestamp, signed inside out (never `--deep`). Embedded frameworks are re-signed with our identity, so library validation stays on | `make-app.sh`, `Packaging/OpMac.entitlements` |
| Entitlements | None. App control uses user grants (Accessibility, System & App Protection Override on macOS 27.3+), not entitlements. No sandbox, because the sandbox blocks app control (docs/feasibility/app-store-sandbox.md) | `Packaging/OpMac.entitlements` |
| Notarisation | `notarytool` with an App Store Connect API key (CI) or a saved keychain profile (owner's Mac). The app and the DMG are both notarised and stapled, so Gatekeeper accepts them offline | `scripts/notarize.sh` |
| Installer | Drag-to-Applications DMG, signed and notarised. No .pkg: nothing needs installing outside the app. Opens as a 640x400 window on a light Coral background (Finder always draws icon labels black on a picture background, so it stays light), app left, Applications right, app icon as the volume icon. Redraw the art with `python3 -I Apps/OpMac/Packaging/dmg/make_background.py` (Pillow); the window layout is written by `dmg_layout.py` with ds_store and mac_alias (MIT, build-only, pinned by hash, installed into `build/.dmg-venv` on first run). `OP_DMG_PLAIN=1` makes a plain window without them | `scripts/make-dmg.sh`, `Packaging/dmg/` |
| Bundled model | `Sevo-X.Y.Z.dmg` ships SmolLM3-3B (MLX 4-bit, 1.75 GB, Apache-2.0) inside the app's Resources/Models; on first launch the app copies (on APFS, clones) it into Application Support/Sevo/Models, so Sevo works with nothing to download (decided 2026-12-12). `Sevo-X.Y.Z-update.dmg` is the same app without it, and the Sparkle feed points there, so updates stay small and keep the model | `OP_BUNDLED_MODEL` in `Packaging/release.env`, `scripts/make-dmg.sh`, `NetworkCenter.adoptBundledModels` |
| Updates | Sparkle 2.10.1 (MIT), EdDSA-signed updates and signed feed, gated by Sevo (see below) | `Sources/OpMac/UpdateController.swift`, `scripts/make-appcast.sh` |
| Login item | `SMAppService.mainApp`, off until the user turns on Settings > General > Open at login | `Sources/OpMac/LoginItem.swift` |
| Checks | Bundle layout (Sparkle, llama.framework, MLX Metal library, icon, no libraries from outside the system or bundle), runtime load check, signature, Developer ID + team, hardened runtime, stapled tickets, Gatekeeper assessment of app and DMG | `scripts/verify.sh` |
| CI | Tag `mac-vX.Y.Z` builds, signs, notarises and uploads a **draft** GitHub release with the DMG and `appcast.xml`. PRs that touch packaging get an unsigned dry run | `.github/workflows/release-mac.yml` |
| Models | Not bundled. Downloaded at runtime through NetworkGate, pinned by SHA-256 in the bundled catalogue | unchanged (M4) |

## Updater: Sparkle, gated (decided by Gagan, 2026-12-07)
Sparkle makes its own connections, so its bytes do not pass through NetworkGate. To keep the network promise:
- Before every check and every download, the app evaluates the same `NetworkPolicy` rules the gate uses (offline switch, HTTPS only, updater hosts `github.com` and `githubusercontent.com`) and stops Sparkle when they say no.
- Every check and download is written to Network Activity, labelled as Sparkle's.
- Sparkle asks the user before its first automatic check (no `SUEnableAutomaticChecks` key), checks at most daily, and sends no system profile. Settings > Updates has the switch and a "Check for Updates…" button.
- Updates must carry our EdDSA signature (`SUPublicEDKey`), the feed itself is signed (`SURequireSignedFeed`), and Sparkle checks the update's signature before extracting it. Sparkle also compares the new app's code signature with the running app's.
- The XPC services in Sparkle.framework are removed, because the app is not sandboxed.
- A build with no Sparkle public key in `Packaging/release.env` has no updater at all (local builds, CI dry runs).

Tester-facing install, uninstall, privacy and known-limitations pages: [docs/testers](../testers/README.md).

## Release flow
1. Merge to `main`. Bump nothing by hand: `CFBundleVersion` is the commit count, the marketing version comes from the tag.
2. `git tag mac-v0.1.0 && git push origin mac-v0.1.0`.
3. The workflow builds, signs, notarises the app, staples it, builds the DMG, signs, notarises and staples it, runs `verify.sh --release`, adds the release to `appcast.xml` and creates a draft release.
4. Download the DMG from the draft, install on a Mac, smoke test (below).
5. Publish the draft, then run **Actions > Publish update** with the tag. It copies the draft's `appcast.xml` to the fixed `updates` release, where `SUFeedURL` points, so testers get the update. (Re-run with an older tag to roll back.)

The same steps run on the owner's Mac without CI:
```sh
OP_VERSION=0.1.0 OP_SIGN_IDENTITY="Developer ID Application: <Name> (<TEAMID>)" \
OP_NOTARY_PROFILE=sevo-notary Apps/OpMac/scripts/release.sh
SPARKLE_BIN=~/Downloads/Sparkle-2.10.1/bin Apps/OpMac/scripts/make-appcast.sh \
  Apps/OpMac/build/Sevo-0.1.0.dmg mac-v0.1.0
```

## Owner to-do (Gagan)
Nothing here can be done from the cloud: it needs your Apple ID, payment and Keychain.

1. **Join the Apple Developer Program** as an Individual at developer.apple.com/programs/enroll: **99 USD a year**. Use your legal name; it appears in the certificate ("Developer ID Application: Your Name"). An Organization membership shows a company name instead but needs a legal entity, a D-U-N-S number and a company website. Note your **Team ID** (Membership details).
2. **Create the Developer ID Application certificate** (only the Account Holder can): Xcode > Settings > Accounts > your team > Manage Certificates > + > Developer ID Application. Then in Keychain Access, find "Developer ID Application: …", export it with its private key as `DeveloperID.p12` with a strong password. Keep a backup somewhere safe: it signs every future release.
3. **Create a notary API key**: App Store Connect > Users and Access > Integrations > App Store Connect API > Team Keys > +, role Developer. Download `AuthKey_<KEYID>.p8` (only downloadable once) and note the **Key ID** and **Issuer ID**. Optional, for releases from your Mac: `xcrun notarytool store-credentials sevo-notary --key AuthKey_<KEYID>.p8 --key-id <KEYID> --issuer <ISSUER>`.
4. **Create the Sparkle signing key**: download `Sparkle-2.10.1.tar.xz` from github.com/sparkle-project/Sparkle/releases, then run `./bin/generate_keys`. It stores the private key in your login Keychain and prints the public key: paste it into `OP_SPARKLE_PUBLIC_KEY` in `Apps/OpMac/Packaging/release.env` (or send it to me). Export the private key for CI with `./bin/generate_keys -x sparkle-private-key.txt`. Losing this key means existing installs can never be updated, so back it up.
5. **Add the GitHub secrets** (repo Settings > Secrets and variables > Actions), for example with `gh secret set NAME < file`:

   | Secret | Value |
   | --- | --- |
   | `MAC_DEVELOPER_ID_P12_BASE64` | `base64 -i DeveloperID.p12` |
   | `MAC_DEVELOPER_ID_P12_PASSWORD` | the export password |
   | `APPLE_NOTARY_KEY_P8_BASE64` | `base64 -i AuthKey_<KEYID>.p8` |
   | `APPLE_NOTARY_KEY_ID` | Key ID |
   | `APPLE_NOTARY_ISSUER_ID` | Issuer ID |
   | `APPLE_TEAM_ID` | Team ID (the release check compares it) |
   | `SPARKLE_ED_PRIVATE_KEY` | contents of `sparkle-private-key.txt` (then delete the file) |

6. **Bundle identifier**: `in.co.gagan.sevo` (decided 2026-12-07, from the owner's domain gagan.co.in). Don't change it after the first signed release: that resets permission grants, the login item and settings, and Sparkle cannot update across it.
7. **Make the repository public before the first update ships** (already planned before alpha). Sparkle cannot log in to read a private repo's release files. Alternative if the code must stay private: a separate public repo only for releases.
8. **Smoke test each release** on your Mac, ideally in a second user account: open the DMG, drag to Applications, open it (no Gatekeeper warning), grant Accessibility / System & App Protection Override, turn on Open at login and log out and in, then install the previous version and check that Sparkle offers and installs the new one. Offline on: "Check for Updates…" must say it's blocked, and Network Activity must show the blocked entry.

## On-Mac runtime check
CI proves the bundle loads both runtimes under the hardened runtime (ad-hoc signed). A real model run needs a Mac with the models, so run this once after a build (about 10 minutes, mostly the downloads; skip a download if the model is already in `~/Library/Application Support/Sevo/Models`):

```sh
cd ~/Projects/SevoByClaude/sevo && git pull
OP_HARDENED_RUNTIME=1 Apps/OpMac/scripts/make-app.sh && Apps/OpMac/scripts/verify.sh
B=Apps/OpMac/build/Sevo.app/Contents/MacOS/OpMac
$B --download-model qwen3.5-4b-mlx-4bit      # 3 GB, once
$B --download-model qwen3.5-4b-q4km          # 2.7 GB, once
$B --infer qwen3.5-4b-mlx-4bit               # expect "ok":true and "tool":"pdf.merge"
$B --infer qwen3.5-4b-q4km
```

Each `--infer` prints one JSON line with load and generation times. The same check on a Developer ID build (after the owner to-do) is step 8's smoke test plus these two lines.

## Costs
- Apple Developer Program: 99 USD a year (needed for Developer ID and notarisation; there is no free path that avoids Gatekeeper warnings).
- Notarisation: free with the membership.
- Sparkle: free (MIT).
- GitHub Actions: a signed release takes about 15 to 25 minutes on a macOS runner. On a private repo macOS minutes count 10x against the plan's included minutes; on a public repo they are free. PR dry runs run only when packaging files change.

## Not done yet
- **Final icon**: the ring-and-check icon is a placeholder in the Coral palette.
- **Runtimes in the UI**: the bundle carries and loads both runtimes, but the Quick Panel does not call a model yet (planner wiring is a later milestone).
- **x86_64 slice in llama.framework**: the prebuilt framework is universal; thinning it to arm64 would save a few MB.
- **macOS 27.3 permissions**: if Apple publishes an entitlement for app-control apps, add it to `OpMac.entitlements` (request it from Apple first) and update onboarding copy.
- **Login item and background scheduler test** on a signed build in /Applications (open item in docs/feasibility).
- Product name, trademark search and final bundle name.
