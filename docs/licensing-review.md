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
     Microsoft's own terms do. MPL 2.0 alone doesn't cover this. The Windows installer
     or first run needs short end-user terms with a "Microsoft components" clause.
   - We indemnify Microsoft against claims about our app. That is accepted by
     distributing.
   - Don't modify those files, and don't use Microsoft trademarks in a way that suggests
     endorsement.
   - MPL 2.0 does not extend to Microsoft's binaries (MPL is per file), so there is no
     conflict with the clause against "source disclosure" licences. Never copy Microsoft
     source files into our MPL tree.
2. **Reference only the Windows App SDK parts we use.** `Microsoft.WindowsAppSDK` 2.7.0
   is a metapackage. It pulls in AI, ML (ONNX Runtime), Widgets, Search and more. With
   `WindowsAppSDKSelfContained` all of that is copied into the app, adding size and more
   licences to list. Referencing `Microsoft.WindowsAppSDK.WinUI` plus Foundation and Base
   would avoid it. This keeps the same SDK and is Gagan's call.
3. **Swift runtime DLLs.** `Apps/OpWin/scripts/build.ps1` copies every DLL in the
   toolchain's runtime folder, test frameworks included (XCTest, Testing). Ship only the
   DLLs the bridge loads. Foundation on Windows has ICU (Unicode License v3), libcurl
   (curl licence), libxml2 (MIT) and zlib built in. Add their full licence texts, with
   the versions from the release toolchain, to `third_party/licences/`.
4. **.NET.** The shell is not self-contained for .NET, so users need the .NET 10 Desktop
   Runtime. If that changes, add the .NET runtime's third-party notices. Record whatever
   the `net10.0-windows` build copies next to the exe (for example `WinRT.Runtime.dll`
   and `Microsoft.Windows.SDK.NET.dll`) once the packaging step exists.
5. **Show the notices.** The Windows shell needs an About and Acknowledgements window
   that shows `THIRD_PARTY_NOTICES.md` (copied next to the exe by `build.ps1`). This
   belongs with PR 5, which owns `Apps/OpWin`.

## Watch

- **Trademark: the LTM colours.** The Quick Panel uses only colours (black, #1A1A1A,
  coral #EC6957, #FF5E4F, #DC3535, #A3A3A3), with no logo or wordmark. A colour palette
  on its own is very unlikely to infringe, and we are in a different market from LTM
  Limited (formerly LTIMindtree, renamed in February 2026). The real exposure is the
  wording. `QuickPanelTheme.swift`, `Apps/OpWin/Shell/Theme.xaml`, `Apps/OpWin/README.md`
  and past PR titles say the palette is "taken from LTM.com". Once the repo is public,
  that reads as a connection with LTM that doesn't exist. Recommended before going
  public: give the palette a neutral name (for example "Coral") and remove LTM references
  from code and docs. Never use the LTM name, logo, fonts or taglines in the product or
  marketing.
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
- **Product name.** No trademark search has been done for "Sevo" or "Op". Do one before
  the public alpha.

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
