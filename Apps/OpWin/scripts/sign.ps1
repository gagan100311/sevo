# Authenticode-signs files for the Windows release. Used by package.ps1 for the app's own
# binaries and by Inno Setup for Setup.exe and the uninstaller.
#   pwsh Apps/OpWin/scripts/sign.ps1 <file> [<file> ...]
#
# OP_SIGN_MODE picks how (default "none"):
#   none   Do nothing (local and CI test builds; Windows shows "Unknown publisher").
#   pfx    A certificate file with its private key: OP_SIGN_PFX_PATH, OP_SIGN_PFX_PASSWORD.
#          Few CAs issue these any more (keys must live in hardware since 2023), but it is
#          handy for a self-made test certificate.
#   store  A certificate in the Windows certificate store, by thumbprint: OP_SIGN_THUMBPRINT.
#          Covers USB tokens and Certum SimplySign (cloud key shown as a store certificate
#          while SimplySign Desktop is signed in), on a machine the owner controls.
# SignPath (the planned route once the repository is public) signs in its own service; the
# release workflow submits files to it instead of calling this script.
# OP_SIGN_TIMESTAMP_URL overrides the RFC 3161 timestamp server.
param([Parameter(Mandatory, ValueFromRemainingArguments)][string[]]$Files)
$ErrorActionPreference = "Stop"

$mode = if ($env:OP_SIGN_MODE) { $env:OP_SIGN_MODE.ToLower() } else { "none" }
if ($mode -eq "none") {
    Write-Host "Not signing (OP_SIGN_MODE=none): $($Files -join ', ')"
    exit 0
}

function Find-SignTool {
    if ($env:OP_SIGNTOOL -and (Test-Path $env:OP_SIGNTOOL)) { return $env:OP_SIGNTOOL }
    $onPath = Get-Command signtool.exe -ErrorAction SilentlyContinue
    if ($onPath) { return $onPath.Source }
    $candidates = @()
    $kits = Join-Path ${env:ProgramFiles(x86)} "Windows Kits\10\bin"
    if (Test-Path $kits) { $candidates += Get-ChildItem $kits -Recurse -Filter signtool.exe | Where-Object { $_.FullName -match '\\x64\\' } }
    # The Microsoft.Windows.SDK.BuildTools NuGet package the shell already restores carries one too.
    $nuget = Join-Path $HOME ".nuget\packages\microsoft.windows.sdk.buildtools"
    if (Test-Path $nuget) { $candidates += Get-ChildItem $nuget -Recurse -Filter signtool.exe | Where-Object { $_.FullName -match '\\x64\\' } }
    $best = $candidates | Sort-Object { [version]($_.FullName -replace '.*\\(\d+\.\d+\.\d+\.\d+)\\.*', '$1') } -ErrorAction SilentlyContinue | Select-Object -Last 1
    if (-not $best) { throw "signtool.exe not found (install the Windows SDK or set OP_SIGNTOOL)" }
    $best.FullName
}

$signtool = Find-SignTool
$timestamp = if ($env:OP_SIGN_TIMESTAMP_URL) { $env:OP_SIGN_TIMESTAMP_URL } else { "http://timestamp.digicert.com" }
$appName = (Import-PowerShellDataFile (Join-Path (Split-Path -Parent $PSScriptRoot) "Packaging\release.psd1")).AppName
$common = @("sign", "/fd", "SHA256", "/td", "SHA256", "/tr", $timestamp, "/d", $appName)

switch ($mode) {
    "pfx" {
        if (-not $env:OP_SIGN_PFX_PATH) { throw "OP_SIGN_MODE=pfx needs OP_SIGN_PFX_PATH" }
        $identity = @("/f", $env:OP_SIGN_PFX_PATH)
        if ($env:OP_SIGN_PFX_PASSWORD) { $identity += @("/p", $env:OP_SIGN_PFX_PASSWORD) }
    }
    "store" {
        if (-not $env:OP_SIGN_THUMBPRINT) { throw "OP_SIGN_MODE=store needs OP_SIGN_THUMBPRINT" }
        $identity = @("/sha1", $env:OP_SIGN_THUMBPRINT)
    }
    default { throw "Unknown OP_SIGN_MODE '$mode' (use none, pfx or store)" }
}

foreach ($file in $Files) {
    # Timestamp servers fail now and then; retry before giving up.
    for ($try = 1; $try -le 3; $try++) {
        & $signtool @common @identity $file
        if ($LASTEXITCODE -eq 0) { break }
        if ($try -eq 3) { throw "signtool failed on $file" }
        Start-Sleep -Seconds (5 * $try)
    }
    & $signtool verify /pa $file
    if ($LASTEXITCODE -ne 0) { throw "signature on $file does not verify" }
}
