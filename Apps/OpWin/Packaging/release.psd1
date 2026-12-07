# Release settings for the Windows edition. Read by scripts/package.ps1 and the release
# workflow. Nothing here is secret: signing keys live in GitHub secrets or with SignPath
# (see docs/release/windows-alpha.md).
@{
    # Shown in the installer, the Start menu and Apps > Installed apps. Same as the Mac app.
    # The product name is not final (trademark search pending); change it here and in nothing else.
    AppName      = "Op"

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
}
