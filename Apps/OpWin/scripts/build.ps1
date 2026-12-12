# Builds the Windows shell: the Swift core DLL (Bridge) and the C# WinUI 3 app (Shell).
# Output: Apps/OpWin/out/<arch>/ with OpWin.exe, OpWinBridge.dll and the Swift runtime DLLs.
#   pwsh Apps/OpWin/scripts/build.ps1 [-Configuration Release] [-Arch x64|ARM64] [-SkipTests] [-FrameworkDependent]
# By default the build is self-contained: the .NET runtime, the Windows App SDK runtime and the
# Swift runtime sit next to OpWin.exe, so the folder runs on a clean PC with nothing installed
# (the same build the installer ships). -FrameworkDependent is a faster developer build that
# needs the .NET 10 Desktop Runtime installed; never hand that one to testers.
# -SelfContained is still accepted (it is the default now).
# Needs the Swift for Windows toolchain (6.2+) and the .NET 10 SDK.
param(
    [string]$Configuration = "Release",
    [ValidateSet("x64", "ARM64")][string]$Arch = "x64",
    [switch]$SkipTests,
    [switch]$SelfContained,
    [switch]$FrameworkDependent
)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$bridge = Join-Path $root "Bridge"
$out = Join-Path $root "out\$Arch"
$stage = Join-Path $root "out\bridge-$Arch"
$swiftConfig = $Configuration.ToLower()

$repo = Split-Path -Parent (Split-Path -Parent $root)

# llama.cpp (the planner's runtime): the official Windows build of the release the Mac uses, with
# import libraries for the Swift linker. Fetched once into vendor\llama\win-x64 (SHA-256 pinned).
$llama = Join-Path $repo "vendor\llama\win-x64"
if ($Arch -ne "x64") { throw "llama.cpp is pinned for x64 only so far" }
if (-not (Test-Path (Join-Path $llama "lib\llama.lib"))) {
    python -I (Join-Path $repo "scripts\fetch_llama_windows.py")
    if ($LASTEXITCODE -ne 0) { throw "fetching llama.cpp failed" }
}
# Bridge tests load OpWinBridge.dll, which imports llama.dll.
$env:Path = (Join-Path $llama "bin") + ";" + $env:Path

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

Remove-Item $stage -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force $stage | Out-Null
Copy-Item (Join-Path $bin "OpWinBridge.dll") $stage -Force
# llama.dll, ggml*.dll (CPU backends for each instruction set, Vulkan) and libomp.dll.
Copy-Item (Join-Path $llama "bin\*.dll") $stage -Force

# PDFium (pdf.readText) is loaded at run time from next to the exe: the pinned build, checked
# against its SHA-256 by fetch_pdfium.py. ARM64 has no pinned build yet; pdf.readText then says so.
if ($Arch -eq "x64") {
    $pdfium = Join-Path $repo "vendor\pdfium\win-x64\pdfium.dll"
    if (-not (Test-Path $pdfium)) {
        python -I (Join-Path $repo "scripts\fetch_pdfium.py") win-x64
        if ($LASTEXITCODE -ne 0) { throw "fetching PDFium failed" }
    }
    Copy-Item $pdfium $stage -Force
}

# WinSparkle (the updater; MIT, pinned release checked against its SHA-256 by fetch_winsparkle.py).
# The shell loads it only when updater.json is next to the exe (installed release builds).
$sparkle = Join-Path $repo "vendor\winsparkle\$($Arch.ToLower())\WinSparkle.dll"
if (-not (Test-Path $sparkle)) {
    python -I (Join-Path $repo "scripts\fetch_winsparkle.py")
    if ($LASTEXITCODE -ne 0) { throw "fetching WinSparkle failed" }
}
Copy-Item $sparkle $stage -Force

# Ship only the Swift runtime DLLs OpWinBridge.dll actually loads (directly or
# transitively), found next to swiftCore.dll on PATH. Not XCTest, Testing etc.
function Get-PeImports([string]$Path) {
    $b = [IO.File]::ReadAllBytes($Path)
    $pe = [BitConverter]::ToInt32($b, 0x3C)
    $sections = [BitConverter]::ToUInt16($b, $pe + 6)
    $optSize = [BitConverter]::ToUInt16($b, $pe + 20)
    $opt = $pe + 24
    $dirs = if ([BitConverter]::ToUInt16($b, $opt) -eq 0x20B) { $opt + 112 } else { $opt + 96 }
    $table = $opt + $optSize
    function ToOffset([uint32]$rva) {
        for ($i = 0; $i -lt $sections; $i++) {
            $s = $table + 40 * $i
            $va = [BitConverter]::ToUInt32($b, $s + 12)
            $size = [Math]::Max([BitConverter]::ToUInt32($b, $s + 8), [BitConverter]::ToUInt32($b, $s + 16))
            if ($rva -ge $va -and $rva -lt $va + $size) { return $rva - $va + [BitConverter]::ToUInt32($b, $s + 20) }
        }
        return -1
    }
    function ReadName([int64]$o) { $e = $o; while ($b[$e] -ne 0) { $e++ }; [Text.Encoding]::ASCII.GetString($b, $o, $e - $o) }
    $names = @()
    # Import table (directory 1, descriptor 20 bytes, name at +12) and delay imports (directory 13, 32 bytes, name at +4).
    foreach ($spec in @(@(1, 20, 12), @(13, 32, 4))) {
        $rva = [BitConverter]::ToUInt32($b, $dirs + 8 * $spec[0])
        if ($rva -eq 0) { continue }
        $o = ToOffset $rva
        while ($o -ge 0) {
            $nameRva = [BitConverter]::ToUInt32($b, $o + $spec[2])
            if ($nameRva -eq 0) { break }
            $names += ReadName (ToOffset $nameRva)
            $o += $spec[1]
        }
    }
    $names
}

$core = Get-Command swiftCore.dll -ErrorAction SilentlyContinue | Select-Object -First 1
if ($core) {
    $runtime = Split-Path $core.Source
    $queue = [Collections.Generic.Queue[string]]::new()
    $queue.Enqueue((Join-Path $stage "OpWinBridge.dll"))
    $seen = @{}
    while ($queue.Count -gt 0) {
        foreach ($dll in Get-PeImports $queue.Dequeue()) {
            $candidate = Join-Path $runtime $dll
            if (-not $seen.ContainsKey($dll.ToLower()) -and (Test-Path $candidate)) {
                $seen[$dll.ToLower()] = $true
                Copy-Item $candidate $stage -Force
                $queue.Enqueue($candidate)
            }
        }
    }
    Write-Host "Swift runtime DLLs shipped: $(($seen.Keys | Sort-Object) -join ', ')"
} else {
    Write-Warning "swiftCore.dll not found on PATH; the app will need the Swift runtime installed."
}

$rid = if ($Arch -eq "ARM64") { "win-arm64" } else { "win-x64" }
$project = Join-Path $root "Shell\OpWin.csproj"
if ($SelfContained -and $FrameworkDependent) { throw "-SelfContained and -FrameworkDependent exclude each other" }
if (-not $FrameworkDependent) {
    Remove-Item $out -Recurse -Force -ErrorAction SilentlyContinue
    # Trimmed (partial mode: only assemblies marked trimmable, such as the .NET libraries and
    # the Windows SDK projection, lose unused code) and English-only satellite resources.
    # The shell uses compiled bindings (x:Bind) and no reflection-based JSON, so it is trim-safe;
    # the release workflow opens the Quick Panel from the installed copy to prove it.
    dotnet publish $project -c $Configuration -r $rid --self-contained true -p:Platform=$Arch "-p:OpBridgeDir=$stage" `
        -p:PublishTrimmed=true -p:TrimMode=partial -p:SatelliteResourceLanguages=en -o $out
} else {
    dotnet build $project -c $Configuration -r $rid -p:Platform=$Arch "-p:OpBridgeDir=$stage" -o $out
}
if ($LASTEXITCODE -ne 0) {
    # The XAML compiler sometimes reports only "WMC9999" (its message resources fail to load);
    # its own output.json holds the real error.
    Get-ChildItem (Join-Path $root "Shell\obj") -Recurse -Filter output.json -ErrorAction SilentlyContinue |
        ForEach-Object { Write-Host "--- $($_.FullName)"; Get-Content $_.FullName }
    throw "dotnet build/publish failed"
}
# The builtin skill manifests (deterministic routes for files, PDFs) ship in skills\ next to the exe.
$skills = Join-Path $out "skills"
New-Item -ItemType Directory -Force $skills | Out-Null
Copy-Item (Join-Path $repo "skills\builtin\*.json") $skills -Force

# The model catalogue (pinned files, sizes, SHA-256) for the downloader and ModelHost.
Copy-Item (Join-Path $repo "catalogue\models.v0.json") $out -Force

# Licence texts ship next to the exe; the About and Acknowledgements window reads them.
foreach ($name in "THIRD_PARTY_NOTICES.md", "LICENSE") {
    $file = Join-Path $repo $name
    if (Test-Path $file) { Copy-Item $file $out -Force } else { Write-Warning "$name not found at the repo root" }
}
if (-not $FrameworkDependent) {
    # Guard: a self-contained build carries its own .NET host and the Windows App SDK runtime.
    # If either is missing, OpWin.exe asks the user to install a runtime on a clean PC.
    foreach ($name in "hostfxr.dll", "coreclr.dll", "Microsoft.WindowsAppRuntime.dll") {
        if (-not (Test-Path (Join-Path $out $name))) { throw "$name is missing: the build is not self-contained" }
    }
    $rc = Get-Content (Join-Path $out "OpWin.runtimeconfig.json") -Raw | ConvertFrom-Json
    if ($rc.runtimeOptions.PSObject.Properties.Name -contains "framework" -or
        $rc.runtimeOptions.PSObject.Properties.Name -contains "frameworks") {
        throw "OpWin.runtimeconfig.json asks for a shared .NET runtime: the build is not self-contained"
    }
}
Write-Host "Built $out\OpWin.exe"
