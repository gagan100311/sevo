# Builds the Windows download: Apps/OpWin/out/release/<AppName>-<version>-<arch>.zip plus
# SHA256SUMS.txt (decided 2026-12-12: a portable zip, no installer). Settings come from
# Packaging/release.psd1.
#   pwsh Apps/OpWin/scripts/package.ps1 -Version 0.1.0 [-Arch x64|ARM64] [-Step all|payload|portable] [-SkipTests] [-NoModel]
#
# Steps (the release workflow runs them separately so SignPath can sign in between):
#   payload    Self-contained build (.NET included), staged in out/package-<arch>/app with
#              TERMS.txt, LICENSE and THIRD_PARTY_NOTICES.md, plus files.txt listing every
#              shipped file. Our own binaries are signed if OP_SIGN_MODE is set (sign.ps1).
#   portable   The staged app plus the bundled model (BundledModel in release.psd1) in
#              out/portable-<arch>/<AppName>, zipped. Unzip and run OpWin.exe; nothing to install.
#              No updater.json, so the in-app updater is off (WinSparkle updates by running an
#              installer). -NoModel leaves the model out (quick local runs).
#   all        Both (default).
# Needs the Swift for Windows toolchain and the .NET 10 SDK.
param(
    [Parameter(Mandatory)][string]$Version,
    [ValidateSet("x64", "ARM64")][string]$Arch = "x64",
    [ValidateSet("all", "payload", "portable")][string]$Step = "all",
    [switch]$SkipTests,
    [switch]$NoModel
)
$ErrorActionPreference = "Stop"
if ($Version -notmatch '^\d+\.\d+\.\d+$') { throw "Version must be X.Y.Z, got $Version" }

$root = Split-Path -Parent $PSScriptRoot             # Apps/OpWin
$repo = Split-Path -Parent (Split-Path -Parent $root)
$config = Import-PowerShellDataFile (Join-Path $root "Packaging\release.psd1")
$package = Join-Path $root "out\package-$Arch"
$payload = Join-Path $package "app"
$release = Join-Path $root "out\release"
$sign = Join-Path $PSScriptRoot "sign.ps1"
# Only binaries we build carry our signature. Microsoft's files are already signed by
# Microsoft; the Swift runtime DLLs are shipped as the toolchain provides them.
$ownBinaries = @("OpWin.exe", "OpWin.dll", "OpWinBridge.dll")

function Render-Terms([string]$Destination) {
    $text = Get-Content (Join-Path $root "Packaging\TERMS.txt") -Raw
    $text = $text.Replace("{{APP_NAME}}", $config.AppName).Replace("{{PUBLISHER}}", $config.Publisher)
    if ($text -match '\{\{') { throw "TERMS.txt has a placeholder package.ps1 does not fill" }
    # CRLF so Notepad shows the line breaks.
    [IO.File]::WriteAllText($Destination, ($text -replace "`r?`n", "`r`n"), [Text.UTF8Encoding]::new($false))
}

if ($Step -in "all", "payload") {
    $buildArgs = @{ Configuration = "Release"; Arch = $Arch; SelfContained = $true }
    if ($SkipTests) { $buildArgs.SkipTests = $true }
    & (Join-Path $PSScriptRoot "build.ps1") @buildArgs

    Remove-Item $package -Recurse -Force -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force $payload | Out-Null
    Copy-Item (Join-Path $root "out\$Arch\*") $payload -Recurse -Force
    # Debug symbols stay out of the download.
    Get-ChildItem $payload -Recurse -Filter *.pdb | Remove-Item -Force
    # The app's UI is English only, so keep only the en-US string resources (.mui) of the
    # Windows App SDK; Windows falls back to them for every other display language.
    Get-ChildItem $payload -Directory | Where-Object { $_.Name -match '^[a-z]{2,3}(-[A-Za-z]+)+$' -and $_.Name -ne 'en-US' } |
        Remove-Item -Recurse -Force
    Render-Terms (Join-Path $payload "TERMS.txt")
    # The updater's settings (Shell/Updater.cs). Builds without this file have no updater.
    $macKey = (Select-String -Path (Join-Path $repo "Apps\OpMac\Packaging\release.env") -Pattern '^OP_SPARKLE_PUBLIC_KEY="([^"]*)"').Matches.Groups[1].Value
    if ($macKey -ne $config.UpdateKey) { throw "UpdateKey in release.psd1 differs from OP_SPARKLE_PUBLIC_KEY in release.env" }
    if (-not (Test-Path (Join-Path $payload "WinSparkle.dll"))) { throw "WinSparkle.dll is missing from the build output" }
    $updater = [ordered]@{ feedUrl = $config.FeedUrl; publicKey = $config.UpdateKey; version = $Version
                           appName = $config.AppName; publisher = $config.Publisher }
    [IO.File]::WriteAllText((Join-Path $payload "updater.json"), ($updater | ConvertTo-Json), [Text.UTF8Encoding]::new($false))
    foreach ($name in "LICENSE", "THIRD_PARTY_NOTICES.md") {
        if (-not (Test-Path (Join-Path $payload $name))) { throw "$name is missing from the build output" }
    }
    # The .NET runtime's own notices travel with the runtime it bundles.
    $dotnetRoot = Split-Path (Get-Command dotnet).Source
    $dotnetNotices = Join-Path $dotnetRoot "ThirdPartyNotices.txt"
    if (Test-Path $dotnetNotices) { Copy-Item $dotnetNotices (Join-Path $payload "DOTNET_THIRD_PARTY_NOTICES.txt") }
    else { Write-Warning ".NET ThirdPartyNotices.txt not found at $dotnetRoot" }

    $toSign = @($ownBinaries | ForEach-Object { Join-Path $payload $_ } | Where-Object { Test-Path $_ })
    if ($toSign.Count -eq 0) { throw "none of $($ownBinaries -join ', ') found in $payload" }
    & $sign @toSign
    if ($LASTEXITCODE -ne 0) { throw "signing the app failed" }

    # Inventory of everything shipped, for the licence registry and the release notes.
    $files = Get-ChildItem $payload -Recurse -File | Sort-Object FullName | ForEach-Object {
        $sig = Get-AuthenticodeSignature $_.FullName -ErrorAction SilentlyContinue
        $signer = if ($sig -and $sig.SignerCertificate) { ($sig.SignerCertificate.Subject -replace '^CN=([^,]+).*', '$1') } else { "-" }
        "{0,-70} {1,12:N0}  {2}" -f $_.FullName.Substring($payload.Length + 1), $_.Length, $signer
    }
    $files | Set-Content (Join-Path $package "files.txt")
    $total = (Get-ChildItem $payload -Recurse -File | Measure-Object Length -Sum).Sum
    Write-Host "Payload: $((Get-ChildItem $payload -Recurse -File).Count) files, $([Math]::Round($total / 1MB, 1)) MB"
    $files | Write-Host
}

if ($Step -in "all", "portable") {
    if (-not (Test-Path (Join-Path $payload "OpWin.exe"))) { throw "No staged app at $payload (run -Step payload first)" }
    $portable = Join-Path $root "out\portable-$Arch\$($config.AppName)"
    Remove-Item (Split-Path $portable) -Recurse -Force -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force $portable | Out-Null
    Copy-Item (Join-Path $payload "*") $portable -Recurse -Force
    # The updater replaces an installed copy by running a new Setup.exe; a portable folder has none.
    Remove-Item (Join-Path $portable "updater.json") -ErrorAction SilentlyContinue
    if (-not $NoModel -and $config.BundledModel) {
        $model = Join-Path $portable "Models\$($config.BundledModel)"
        python -I (Join-Path $repo "scripts\fetch_bundled_model.py") $config.BundledModel --out (Join-Path $repo "vendor\models\$($config.BundledModel)")
        if ($LASTEXITCODE -ne 0) { throw "fetching the bundled model $($config.BundledModel) failed" }
        New-Item -ItemType Directory -Force $model | Out-Null
        Copy-Item (Join-Path $repo "vendor\models\$($config.BundledModel)\*") $model -Recurse -Force
    }
    New-Item -ItemType Directory -Force $release | Out-Null
    $name = "$($config.AppName)-$Version-$Arch"
    $zip = Join-Path $release "$name.zip"
    Remove-Item $zip -ErrorAction SilentlyContinue
    # The zip holds the <AppName> folder. Model weights are stored (deflate gains nothing and
    # would grow them slightly); everything else gets the strongest deflate, to stay under 2 GiB.
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    $archive = [IO.Compression.ZipFile]::Open($zip, [IO.Compression.ZipArchiveMode]::Create)
    try {
        $base = Split-Path $portable
        foreach ($file in Get-ChildItem $portable -Recurse -File) {
            $entry = $file.FullName.Substring($base.Length + 1).Replace('\', '/')
            $level = if ($file.Extension -in ".gguf", ".safetensors") { [IO.Compression.CompressionLevel]::NoCompression }
                     else { [IO.Compression.CompressionLevel]::SmallestSize }
            [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, $file.FullName, $entry, $level)
        }
    } finally {
        $archive.Dispose()
    }
    $size = (Get-Item $zip).Length
    # GitHub refuses release files of 2 GiB or more; keep a margin.
    if ($size -ge 2GB - 4MB) { throw "$name.zip is $([Math]::Round($size / 1GB, 2)) GiB: over GitHub's 2 GiB release-file cap" }
    $hash = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLower()
    $sums = Join-Path $release "SHA256SUMS.txt"
    $lines = @(if (Test-Path $sums) { Get-Content $sums | Where-Object { $_ -notmatch [regex]::Escape(" $name.zip") + '$' } })
    ($lines + "$hash  $name.zip") | Set-Content $sums
    Write-Host "Built $zip ($([Math]::Round($size / 1MB, 1)) MB, sha256 $hash)"
}
