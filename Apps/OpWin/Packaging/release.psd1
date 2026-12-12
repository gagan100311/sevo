# Release settings for the Windows edition. Read by scripts/package.ps1 and the release
# workflow. Nothing here is secret: signing keys live in GitHub secrets or with SignPath
# (see docs/release/windows-alpha.md).
@{
    # The app's name (folder in the zip, window titles, data folder). Same as the Mac app.
    # Must match OP_APP_NAME in Apps/OpMac/Packaging/release.env.
    AppName      = "Sevo"

    # Who distributes the app. Appears in the release notes and file metadata, and as "we" in
    # TERMS.txt. Should match the name on the code-signing certificate once there is one.
    Publisher    = "The LTM developers"

    AppUrl       = "https://github.com/gagan100311/sevo"

    # Matches TargetPlatformMinVersion in Shell/OpWin.csproj (Windows 10 2004).
    MinWindows   = "10.0.19041"

    # WinSparkle update feed (decided 2026-12-09), at the fixed release tag "updates". Unused
    # while Windows ships as a portable zip (2026-12-12): WinSparkle updates by running an
    # installer, so the zip has no updater.json and the release workflow writes no feed.
    FeedUrl      = "https://github.com/gagan100311/sevo/releases/download/updates/appcast-windows.xml"

    # EdDSA public key of the update signatures: the same key as the Mac's Sparkle feed
    # (OP_SPARKLE_PUBLIC_KEY in Apps/OpMac/Packaging/release.env; package.ps1 checks they match).
    UpdateKey    = "0sgrBjFAkidN1bRkYgFoUSkr7touJfQVuLwPtTxPclY="

    # Model shipped inside the portable zip (decided 2026-12-12): a catalogue id. SmolLM3-3B is
    # the largest pinned model that keeps the zip under GitHub's 2 GiB release-file cap.
    # Must match OP_BUNDLED_MODEL in Apps/OpMac/Packaging/release.env (same model, its MLX build).
    BundledModel = "smollm3-3b-q4km"
}
