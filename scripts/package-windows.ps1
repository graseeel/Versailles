# Package Versailles for Windows: stages the release executable with all
# required Swift/VC++ runtime DLLs and compiles Versailles-Setup-<version>.exe
# using Inno Setup 6.
#
# Usage:
#   pwsh -File scripts\package-windows.ps1
#   pwsh -File scripts\package-windows.ps1 -Version 0.2.0 -SkipBuild
#
# To try the installer itself, the build already made for the tests is enough, and packing it takes seconds:
#   pwsh -File scripts\package-windows.ps1 -SkipBuild -Configuration debug -Compression none -Version 0.0.1
#
# -ReportUrl, or VERSAILLES_REPORT_URL when set, is the HTTPS address that receives "Report a
# problem", as in scripts\package-app.sh. Without it the app only offers to copy or save the report.
# -ForRelease (a version to publish) stops the packaging when no address was given; test builds omit it.
[CmdletBinding()]
param(
    [string]$Version = "",
    [string]$ReportUrl = "",
    [switch]$ForRelease,
    [switch]$SkipBuild,
    [string]$StageDir = "",
    [string]$OutDir = "",
    [ValidateSet("release", "debug")]
    [string]$Configuration = "release",
    # Where the build is, as in `swift build --scratch-path`.
    [string]$ScratchPath = "",
    [string]$Compression = "lzma2/max",
    # Only for the rollback proof: package an installer whose app cannot start.
    [switch]$BreakApp
)

$ErrorActionPreference = "Stop"

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
if ([string]::IsNullOrWhiteSpace($Version)) {
    $tag = (git -C $RepoRoot tag --sort=-v:refname 2>$null | Select-Object -First 1)
    if ($tag) { $Version = ($tag -replace '^v', '').Trim() } else { $Version = "0.2.0" }
}
if ([string]::IsNullOrWhiteSpace($ScratchPath)) {
    $ScratchPath = Join-Path $RepoRoot ".build"
}
if ([string]::IsNullOrWhiteSpace($StageDir)) {
    $StageDir = Join-Path $ScratchPath "dist\Versailles"
}
if ([string]::IsNullOrWhiteSpace($OutDir)) {
    $OutDir = Join-Path $ScratchPath "dist"
}
if ([string]::IsNullOrWhiteSpace($ReportUrl) -and $env:VERSAILLES_REPORT_URL) {
    $ReportUrl = $env:VERSAILLES_REPORT_URL
}
$ReportUrl = $ReportUrl.Trim()
if ($ForRelease -and ($Configuration -ne "release" -or $BreakApp)) {
    throw "[package-windows] ERROR: -ForRelease requires a release build without -BreakApp."
}
if ($ForRelease -and $ReportUrl -eq "") {
    throw "[package-windows] ERROR: a release package needs a report address. Pass -ReportUrl or set VERSAILLES_REPORT_URL (omit -ForRelease for a test build); nothing was built."
}
if ($ReportUrl -ne "") {
    if ($ReportUrl -match '[^\x00-\x7F]') {
        throw "[package-windows] ERROR: use an ASCII report address with an encoded host and path."
    }
    $valid = $false
    if ($ReportUrl -notmatch '\s') {
        try {
            $uri = [System.Uri]$ReportUrl
            $valid = $uri.IsAbsoluteUri -and $uri.Scheme -eq "https" -and $uri.Host -ne "" `
                -and [string]::IsNullOrEmpty($uri.UserInfo) -and $ReportUrl -notmatch '[?#]'
        } catch { $valid = $false }
    }
    if (-not $valid) {
        throw "[package-windows] ERROR: the report address must be a clean https:// URL without credentials, query or fragment. Fix -ReportUrl or VERSAILLES_REPORT_URL and pack again; nothing was built."
    }
    Write-Host "[package-windows] Report address: $ReportUrl"
}

function Find-VCVars64 {
    $candidates = @(
        "${env:ProgramFiles(x86)}\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat",
        "$env:ProgramFiles\Microsoft Visual Studio\2022\Community\VC\Auxiliary\Build\vcvars64.bat",
        "$env:ProgramFiles\Microsoft Visual Studio\2022\Enterprise\VC\Auxiliary\Build\vcvars64.bat",
        "$env:ProgramFiles\Microsoft Visual Studio\2022\Professional\VC\Auxiliary\Build\vcvars64.bat"
    )
    foreach ($p in $candidates) {
        if (Test-Path $p) { return $p }
    }
    throw "vcvars64.bat not found. Install Visual Studio 2022 Build Tools (C++ workload)."
}

function Find-SwiftRuntimeDir {
    $localRoot = Join-Path $env:LOCALAPPDATA "Programs\Swift\Runtimes"
    if (Test-Path $localRoot) {
        $match = Get-ChildItem $localRoot -Directory | Sort-Object Name -Descending | ForEach-Object {
            Join-Path $_.FullName "usr\bin"
        } | Where-Object { Test-Path (Join-Path $_ "Foundation.dll") } | Select-Object -First 1
        if ($match) { return $match }
    }
    $swiftCmd = Get-Command swift.exe -ErrorAction SilentlyContinue
    if ($swiftCmd) {
        $dir = Split-Path $swiftCmd.Source -Parent
        if (Test-Path (Join-Path $dir "Foundation.dll")) { return $dir }
    }
    throw "Swift runtime DLL directory (containing Foundation.dll) not found."
}

function Find-VCRedistDir {
    $vsRoot = Split-Path (Split-Path (Split-Path (Split-Path (Find-VCVars64) -Parent) -Parent) -Parent) -Parent
    $redistRoot = Join-Path $vsRoot "VC\Redist\MSVC"
    if (Test-Path $redistRoot) {
        $crt = Get-ChildItem $redistRoot -Directory -Recurse -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -match '\\x64\\Microsoft\.VC\d+\.CRT$' } |
            Sort-Object FullName -Descending |
            Select-Object -First 1
        if ($crt) { return $crt.FullName }
    }
    return $null
}

function Find-ISCC {
    $cmd = Get-Command ISCC.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $candidates = @(
        "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe",
        "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe",
        "$env:ProgramFiles\Inno Setup 6\ISCC.exe"
    )
    foreach ($p in $candidates) {
        if (Test-Path $p) { return $p }
    }
    throw "Inno Setup 6 (ISCC.exe) not found. Install with: winget install --id JRSoftware.InnoSetup --exact"
}

function Get-DirectDependents([string]$BinaryPath) {
    $out = dumpbin /nologo /dependents $BinaryPath
    if ($LASTEXITCODE -ne 0) {
        throw "dumpbin /dependents failed for $BinaryPath"
    }
    $deps = @()
    foreach ($line in $out) {
        if ($line -match '^\s+(\S+\.dll)\s*$') {
            $deps += $Matches[1]
        }
    }
    return $deps
}

Write-Host "[package-windows] Version: $Version"
$vcvars = Find-VCVars64
$swiftRuntimeDir = Find-SwiftRuntimeDir
$vcRedistDir = Find-VCRedistDir
$iscc = Find-ISCC

Write-Host "[package-windows] Swift runtime: $swiftRuntimeDir"
if ($vcRedistDir) { Write-Host "[package-windows] VC++ redist fallback: $vcRedistDir" }
Write-Host "[package-windows] Inno Setup: $iscc"

$buildScript = Join-Path $RepoRoot "scripts\build-windows.cmd"
if (-not $SkipBuild) {
    Write-Host "[package-windows] Building VersaillesWinApp ($Configuration, WINDOWS subsystem)..."
    & cmd /c "`"$buildScript`" build --build-system native -c $Configuration --scratch-path `"$ScratchPath`" --product VersaillesWinApp -Xlinker /SUBSYSTEM:WINDOWS -Xlinker /ENTRY:mainCRTStartup"
    if ($LASTEXITCODE -ne 0) {
        throw "Build failed with exit code $LASTEXITCODE"
    }
}

$builtExe = Join-Path $ScratchPath "x86_64-unknown-windows-msvc\$Configuration\VersaillesWinApp.exe"
if (-not (Test-Path $builtExe)) {
    throw "Binary not found at $builtExe"
}

# The tools of the compiler, once for all the calls below: getting them ready takes seconds.
foreach ($line in (cmd /c "call `"$vcvars`" >nul 2>nul && set PATH")) {
    if ($line -match '^PATH=(.*)$') { $env:PATH = $Matches[1] }
}

$iconPath = Join-Path $RepoRoot "Resources\AppIcon\AppIcon.ico"
if (-not (Test-Path $iconPath)) {
    throw "Icon not found at $iconPath"
}

# Prepare clean stage directory.
if (Test-Path $StageDir) {
    Remove-Item $StageDir -Recurse -Force
}
New-Item -ItemType Directory -Path $StageDir -Force | Out-Null
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null

$stagedExe = Join-Path $StageDir "Versailles.exe"
Copy-Item $builtExe $stagedExe -Force
if ($BreakApp) {
    [IO.File]::WriteAllBytes($stagedExe, [byte[]](0x4d, 0x5a, 0x00, 0x00))
}
Copy-Item $iconPath (Join-Path $StageDir "AppIcon.ico") -Force
Copy-Item (Join-Path $RepoRoot "LICENSE") (Join-Path $StageDir "LICENSE") -Force
Copy-Item (Join-Path $RepoRoot "NOTICE") (Join-Path $StageDir "NOTICE") -Force
# What knows the name by its sound (SoundOfTheName): without it, only the words count.
Copy-Item (Join-Path $RepoRoot "Resources\NameSound\versailles.f16") (Join-Path $StageDir "versailles.f16") -Force
# Settings > General reads it.
Set-Content (Join-Path $StageDir "version.txt") $Version -Encoding ascii
if ($ReportUrl -ne "") {
    Set-Content (Join-Path $StageDir "report_url.txt") $ReportUrl -Encoding ascii
}

# Compute transitive runtime DLL closure from Swift runtime and VC++ redist dirs.
# Anything not present in those directories is treated as a Windows OS system DLL.
$searchDirs = @($swiftRuntimeDir)
if ($vcRedistDir) { $searchDirs += $vcRedistDir }

$visited = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
$copied = New-Object 'System.Collections.Generic.List[string]'
$queue = New-Object 'System.Collections.Generic.Queue[string]'
$queue.Enqueue($builtExe)

while ($queue.Count -gt 0) {
    $current = $queue.Dequeue()
    $deps = Get-DirectDependents -BinaryPath $current
    foreach ($dll in $deps) {
        if (-not $visited.Add($dll)) { continue }
        $found = $null
        foreach ($dir in $searchDirs) {
            $candidate = Join-Path $dir $dll
            if (Test-Path $candidate) {
                $found = $candidate
                break
            }
        }
        if ($found) {
            $dest = Join-Path $StageDir $dll
            Copy-Item $found $dest -Force
            $copied.Add($dll)
            $queue.Enqueue($found)
        }
    }
}

Write-Host "[package-windows] Bundled $($copied.Count) runtime DLLs:"
($copied | Sort-Object) | ForEach-Object { Write-Host "  - $_" }

# WINDOWS GUI, so no console window flashes. The build for the tests is a console one.
if (-not $BreakApp) {
    if ($Configuration -eq "debug") { editbin /nologo /SUBSYSTEM:WINDOWS $stagedExe }
    if (-not (dumpbin /headers $stagedExe | Select-String "2 subsystem \(Windows GUI\)")) {
        throw "$stagedExe is not a Windows GUI executable"
    }
}

$issPath = Join-Path $PSScriptRoot "installer.iss"
Write-Host "[package-windows] Compiling installer with Inno Setup..."
& $iscc "/DMyAppVersion=$Version" "/DStageDir=$StageDir" "/DOutDir=$OutDir" "/DRepoRoot=$RepoRoot" "/DMyCompression=$Compression" $issPath
if ($LASTEXITCODE -ne 0) {
    throw "ISCC failed with exit code $LASTEXITCODE"
}

$installer = Join-Path $OutDir "Versailles-Setup-$Version.exe"
if (-not (Test-Path $installer)) {
    throw "Expected installer not found at $installer"
}
$sizeMB = [Math]::Round((Get-Item $installer).Length / 1MB, 2)
Write-Host "[package-windows] Done: $installer ($sizeMB MB)"
