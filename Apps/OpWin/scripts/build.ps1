# Builds the Windows shell: the Swift core DLL (Bridge) and the C# WinUI 3 app (Shell).
# Output: Apps/OpWin/out/<arch>/ with OpWin.exe, OpWinBridge.dll and the Swift runtime DLLs.
#   pwsh Apps/OpWin/scripts/build.ps1 [-Configuration Release] [-Arch x64|ARM64] [-SkipTests]
# Needs the Swift for Windows toolchain (6.2+) and the .NET 10 SDK.
param(
    [string]$Configuration = "Release",
    [ValidateSet("x64", "ARM64")][string]$Arch = "x64",
    [switch]$SkipTests
)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$bridge = Join-Path $root "Bridge"
$out = Join-Path $root "out\$Arch"
$stage = Join-Path $root "out\bridge-$Arch"
$swiftConfig = $Configuration.ToLower()

Push-Location $bridge
try {
    swift build -c $swiftConfig
    if ($LASTEXITCODE -ne 0) { throw "swift build failed" }
    if (-not $SkipTests) {
        swift test
        if ($LASTEXITCODE -ne 0) { throw "swift test failed" }
    }
    $bin = (swift build -c $swiftConfig --show-bin-path).Trim()
} finally {
    Pop-Location
}

New-Item -ItemType Directory -Force $stage | Out-Null
Copy-Item (Join-Path $bin "OpWinBridge.dll") $stage -Force

# The Swift runtime (swiftCore.dll, Foundation.dll, ...) ships with the app so it
# runs without the toolchain installed. Found next to swiftCore.dll on PATH.
$core = Get-Command swiftCore.dll -ErrorAction SilentlyContinue | Select-Object -First 1
if ($core) {
    Get-ChildItem (Split-Path $core.Source) -Filter *.dll | Copy-Item -Destination $stage -Force
} else {
    Write-Warning "swiftCore.dll not found on PATH; the app will need the Swift runtime installed."
}

$rid = if ($Arch -eq "ARM64") { "win-arm64" } else { "win-x64" }
dotnet build (Join-Path $root "Shell\OpWin.csproj") -c $Configuration -r $rid -p:Platform=$Arch "-p:OpBridgeDir=$stage" -o $out
if ($LASTEXITCODE -ne 0) {
    # The XAML compiler sometimes reports only "WMC9999" (its message resources fail to load);
    # its own output.json holds the real error.
    Get-ChildItem (Join-Path $root "Shell\obj") -Recurse -Filter output.json -ErrorAction SilentlyContinue |
        ForEach-Object { Write-Host "--- $($_.FullName)"; Get-Content $_.FullName }
    throw "dotnet build failed"
}
Write-Host "Built $out\OpWin.exe"
