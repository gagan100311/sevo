# Licensing review (2026-12-07)

Scope: everything the repository uses or ships as of `main` at 28e7164, plus the
Windows shell in PR 5 (`Apps/OpWin`). Sevo itself is MPL 2.0. The inventory lives in
[third_party/components.json](../third_party/components.json) and the notices in
[THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md). This is an engineering review,
not legal advice.

## Summary

- **Nothing is breached today**, because nothing has been distributed yet: the repo
  is private and no build has gone to anyone else.
- **A Mac build with the inference providers would have breached notice terms.** The
  old `Providers/THIRD-PARTY-NOTICES.md` listed only top-level packages. It missed the
  copyright lines that MIT and BSD require, two BSD components (PocketFFT in MLX,
  PicoJSON in XGrammar), several vendored MIT components (fmt, nlohmann/json, stb_image,
  llamafile sgemm), and the Apache NOTICE files (XGrammar, Swift Crypto, Swift ASN.1).
  Nothing in the app showed them. This PR fixes all of that.
- **Every licence works with MPL 2.0.** All code dependencies are MIT, MIT-0, BSD or
  Apache 2.0. There is no GPL, LGPL or AGPL anywhere. The one proprietary component
  is Microsoft's Windows App SDK runtime, which may be redistributed on conditions (below).
- **Models: no use restrictions.** Qwen3.5-4B and SmolLM3-3B are Apache 2.0 on their
  model cards, with no acceptable-use policy. We don't redistribute the weights: the app
  downloads them from Hugging Face after the user accepts the licence.

## Must do before distributing the Windows app

1. **Windows App SDK terms** (Microsoft Software License Terms, section 3, for files the
   NuGet package places next to the app):
   - End users must agree to terms that protect Microsoft's code at least as much as
     Microsoft's own terms do. MPL 2.0 alone doesn't cover this. Drafted:
     `Apps/OpWin/Packaging/TERMS.txt`, shown on the installer's licence page and in About
     and Acknowledgements (docs/release/windows-alpha.md). Owner review pending.
   - We indemnify Microsoft against claims about our app. That is accepted by
     distributing.
   - Don't modify those files, and don't use Microsoft trademarks in a way that suggests
     endorsement.
   - MPL 2.0 does not extend to Microsoft's binaries (MPL is per file), so there is no
     conflict with the clause against "source disclosure" licences. Never copy Microsoft
     source files into our MPL tree.
2. **Reference only the Windows App SDK parts we use.** Done in PR 5 (Gagan's decision):
   the shell references the WinUI, Foundation and Base sub-packages, not the metapackage,
   which would have pulled AI, ML (ONNX Runtime), Widgets and Search into the app. WinUI
   brings InteractiveExperiences (same Microsoft terms) and the WebView2 SDK (BSD-3-Clause,
   recorded).
3. **Swift runtime DLLs.** PR 5 ships only the DLLs the bridge imports (no test
   frameworks). That set includes ICU 74.1 in `_FoundationICU.dll` (Unicode License v3;
   its full LICENSE, with the third-party data and code ICU includes, is recorded as the
   `icu` entry) and the Microsoft Visual C++ runtime (msvcp140,
   vcruntime140, vcruntime140_1). The C++ runtime is Distributable Code under the
   Visual Studio licence terms: ship it unmodified, and cover it in the same end-user
   terms as the Windows App SDK (or install the VC++ Redistributable instead).
   FoundationNetworking and FoundationXML are not shipped, so libcurl, libxml2 and zlib
   are not distributed from the toolchain (confirmed by the DLL list `build.ps1` prints in
   the Windows shell workflow; the zlib in the notices is the PDF engine's copy). The
   licence check reads the Swift version pinned in the Windows workflows and fails when
   it moves away from the registry, so a toolchain update brings a review of the ICU
   version and text with it.
4. **.NET.** The installer ships the app self-contained, so the .NET 10 runtime (MIT)
   travels with it and its `ThirdPartyNotices.txt` ships as
   `DOTNET_THIRD_PARTY_NOTICES.txt`. `WinRT.Runtime.dll` (C#/WinRT, MIT) and
   `Microsoft.Windows.SDK.NET.dll` (Windows SDK terms, Distributable Code, covered by the
   Microsoft clause in TERMS.txt) are recorded. Each release's `files.txt` lists every
   shipped file; check it against the registry when the SDK changes.
5. **Show the notices.** Done in PR 5: an About and Acknowledgements window shows
   `THIRD_PARTY_NOTICES.md` and `LICENSE`, which `build.ps1` copies next to the exe.

## Watch

- **Trademark: the Quick Panel palette.** The palette ("Coral": black, #1A1A1A, coral
  #EC6957, #FF5E4F, #DC3535, #A3A3A3) is colours only, with no logo or wordmark. On its
  own, a palette is very unlikely to infringe. Code and docs used to name the brand it
  was inspired by. Those references were removed on 2026-12-07 (Gagan's decision); older
  commits and PR titles still mention it. Don't bring third-party brand names, logos,
  fonts or taglines into the product, code or marketing.
- **Model names.** Apache 2.0 grants no trademark rights. Use "Qwen" and "SmolLM" only to
  say which model runs ("runs Qwen3.5-4B"), never their logos.
- **New models.** Check the licence on the model card for every new model. Some Qwen
  sizes and versions have used the "Qwen License" or "Qwen Research License", and Gemma
  has a prohibited-use policy. `Providers/README.md` allows only Apache 2.0 or MIT
  models. CI checks that the catalogue's licence matches the registry, but a person has
  to check it against the card.
- **If we ever host or bundle model weights** (rather than the user downloading them
  from Hugging Face): ship the Apache 2.0 licence with them, keep upstream notices, and
  say they were quantised by a third party.
- **SF Symbols.** The Mac menu bar icon (`checkmark.shield`) is an SF Symbol. Apple's
  licence allows it in apps on Apple platforms only. Don't use SF Symbols in the Windows
  app, the website or marketing. The Windows app uses Segoe Fluent Icons through the
  system font, which is fine as long as we don't bundle the font file.
- **Fonts.** Both apps use only system fonts. Nothing is bundled.
- **Copied code.** None found. `SHA256.swift` is written from FIPS 180-4. AGENTS.md now
  says that copied code must be recorded like any dependency.
- **App Store edition.** MPL 2.0 is compatible with App Store distribution, unlike GPL.
  No change needed if proposal 16 goes ahead.
- **Product name.** A knockout search for "Sevo" (USPTO and the WIPO Global Brand Database,
  classes 9 and 42, December 2026) found no live mark for software or AI assistants in the US,
  India, the EU or the UK. Before 1.0, a paid edition or the App Store, get a professional
  clearance, in particular for the EU (Severin's SEVO, appliances) and Japan (SEVO+, classes 9
  and 42). Not legal advice.

## How it is enforced

`python3 -I scripts/third_party.py --check .` runs in CI (lint job). It fails when:
- any SwiftPM pin, `.package(url:)`, release `binaryTarget`, NuGet `PackageReference` or
  catalogue model has no registry entry;
- a pinned version differs from the registry (so a version bump forces a licence re-check);
- a licence is not on the allowed list (proprietary licences need an explicit review entry);
- an MIT or BSD entry lacks its licence text, or a listed licence or NOTICE file is missing;
- `THIRD_PARTY_NOTICES.md` is not regenerated after a registry change.

Vendored code, assets and hand-copied runtimes can't be detected automatically. They are
recorded by hand (`vendoredIn` or `manual`), as AGENTS.md requires.
