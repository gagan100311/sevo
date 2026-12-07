; Inno Setup script for the Windows edition. Built by scripts/package.ps1, which passes
; every value below with /D from Packaging/release.psd1; don't run it by hand.
; Works with Inno Setup 6.3+ and 7.x.
;
; Per-user install into %LOCALAPPDATA%\Programs\<AppName>, no administrator prompt.
; The end-user terms (TERMS.txt, rendered from Packaging/TERMS.txt) must be accepted
; before anything is installed. Uninstalling keeps the user's data in %LOCALAPPDATA%\Sevo.

#ifndef AppName
  #error Run scripts/package.ps1 instead of compiling this script directly.
#endif

[Setup]
AppId={{{#AppId}}
AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersion}
AppPublisher={#Publisher}
AppPublisherURL={#AppUrl}
AppSupportURL={#AppUrl}
VersionInfoVersion={#FileVersion}
VersionInfoProductName={#AppName}
DefaultDirName={autopf}\{#AppName}
DisableProgramGroupPage=yes
DisableDirPage=auto
PrivilegesRequired=lowest
ArchitecturesAllowed={#ArchAllowed}
ArchitecturesInstallIn64BitMode={#ArchAllowed}
MinVersion={#MinWindows}
LicenseFile={#TermsFile}
AppMutex={#AppMutex}
CloseApplications=yes
RestartApplications=no
OutputDir={#OutputDir}
OutputBaseFilename={#OutputName}
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
UninstallDisplayName={#AppName}
UninstallDisplayIcon={app}\OpWin.exe
SetupIconFile={#SetupIcon}
#ifdef SignTool
; Signs the uninstaller as well as Setup.exe (the payload is signed before this runs).
SignTool={#SignTool}
SignedUninstaller=yes
#endif

[Tasks]
Name: "startup"; Description: "Start {#AppName} when I sign in to Windows"; Flags: unchecked
Name: "desktopicon"; Description: "Add a desktop shortcut"; Flags: unchecked

[Files]
Source: "{#PayloadDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#AppName}"; Filename: "{app}\OpWin.exe"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\OpWin.exe"; Tasks: desktopicon

[Registry]
; Per-user. A later in-app "Open at login" setting should use this same value.
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "{#AppName}"; ValueData: """{app}\OpWin.exe"""; Flags: uninsdeletevalue; Tasks: startup
; Builds from before the product was named Sevo used "Op" as the value name; an upgrade removes it.
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: none; ValueName: "Op"; Flags: deletevalue

[Run]
Filename: "{app}\OpWin.exe"; Description: "Start {#AppName} now"; Flags: nowait postinstall skipifsilent
