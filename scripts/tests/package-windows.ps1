$ErrorActionPreference = "Stop"
$package = Join-Path $PSScriptRoot "../package-windows.ps1"
$scratch = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())

foreach ($option in @(@{ Configuration = "debug" }, @{ BreakApp = $true })) {
    try {
        & $package -Version 0.0.1 -SkipBuild -ScratchPath $scratch -ForRelease -ReportUrl "https://example.invalid/report" @option
        throw "Accepted a test build for release."
    } catch {
        if ($_.Exception.Message -notlike "*-ForRelease requires*") { throw }
    }
}

try {
    & $package -Version 0.0.1 -SkipBuild -ScratchPath $scratch -ReportUrl "https://example.invalid/relat$([char]0xf3)rio"
    throw "Accepted a report URL that would change when saved."
} catch {
    if ($_.Exception.Message -notlike "*ASCII*") { throw }
}
