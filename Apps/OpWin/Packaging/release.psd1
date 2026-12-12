# Release settings for the Windows edition. Read by scripts/package.ps1 and the release
# workflow. Nothing here is secret: signing keys live in GitHub secrets or with SignPath
# (see docs/release/windows-alpha.md).
@{
    # Shown in the installer, the Start menu and Apps > Installed apps. Same as the Mac app.
    # Must match OP_APP_NAME in Apps/OpMac/Packaging/release.env.
    AppName      = "Sevo"

    # Who distributes the app. Appears in the installer, in Installed apps and as "we" in
    # TERMS.txt. Should match the name on the code-signing certificate once there is one.
    Publisher    = "The LTM developers"

    # Never change: Windows uses it to recognise upgrades and the uninstall entry.
    AppId        = "0699A507-8E17-4D68-95D1-73835F063E69"

    AppUrl       = "https://github.com/gagan100311/sevo"

    # Matches TargetPlatformMinVersion in Shell/OpWin.csproj (Windows 10 2004).
    MinWindows   = "10.0.19041"

    # Single-instance mutex from Shell/Program.cs: the installer and uninstaller ask the
    # user to quit a running copy instead of replacing files under it.
    AppMutex     = "Local\Op.Windows.Shell"

    # WinSparkle update feed (decided 2026-12-09). A fixed release tag "updates" holds the feed,
    # so it does not depend on whether the latest GitHub release is a Mac or a Windows one;
    # scripts/make_appcast_windows.py writes it and release-windows.yml publishes it.
    FeedUrl      = "https://github.com/gagan100311/sevo/releases/download/updates/appcast-windows.xml"

    # EdDSA public key of the update signatures: the same key as the Mac's Sparkle feed
    # (OP_SPARKLE_PUBLIC_KEY in Apps/OpMac/Packaging/release.env; package.ps1 checks they match).
    UpdateKey    = "0sgrBjFAkidN1bRkYgFoUSkr7touJfQVuLwPtTxPclY="

    # Model shipped inside the full installer (decided 2026-12-12): a catalogue id. SmolLM3-3B is
    # the largest pinned model that keeps Setup.exe under GitHub's 2 GiB release-file cap.
    # Must match OP_BUNDLED_MODEL in Apps/OpMac/Packaging/release.env (same model, its MLX build).
    BundledModel = "smollm3-3b-q4km"
}
