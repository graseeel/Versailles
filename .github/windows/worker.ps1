param($Run, $Sha, $Ref)
# The desktop chooses the ref itself. Never fetch an arbitrary SHA from a fork.
$ErrorActionPreference = 'Stop'
Set-Location C:\ci\src
$watch = [Diagnostics.Stopwatch]::StartNew()
$repo = 'graseeel/Versailles'
$scratch = 'C:\ci\cache'
if ($Ref -eq 'main') {
    $branch = 'refs/heads/main'
    $scratch = 'C:\ci\src\.build'
} else {
    $pr = Invoke-RestMethod "https://api.github.com/repos/$repo/pulls/$Ref" -TimeoutSec 15
    # Ids survive a change of owner or name. A deleted fork has no head repository.
    if (!$pr.base.repo.id -or $pr.head.repo.id -ne $pr.base.repo.id -or $pr.merge_commit_sha -ne $Sha) { exit 2 }
    $branch = "refs/pull/$Ref/merge"
}
$env:GIT_TERMINAL_PROMPT = '0'
git -c credential.helper= fetch --quiet --no-tags --depth=1 "https://github.com/$repo.git" $branch
if ($LASTEXITCODE -or (git rev-parse FETCH_HEAD) -ne $Sha) { exit 2 }
git clean -ffdxq
if ($LASTEXITCODE) { exit 2 }
git checkout --quiet --force --detach FETCH_HEAD
if ($LASTEXITCODE -or (git rev-parse HEAD) -ne $Sha) { exit 2 }
"Checkout $([int]$watch.Elapsed.TotalSeconds) 0" | Set-Content "C:\ci\$Run.txt" -Encoding ascii
$env:SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH = '64'
function Step($Name, [string[]]$Flags, $Minutes = 20, [switch]$Informative) {
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $log = "C:\ci\$Run-$Name.log"
    $cmd = ".\scripts\build-windows.cmd $Flags --scratch-path $Scratch > $log 2>&1"
    $window = if ($Name -in 'WindowsPillTests', 'RealAppsInformative') { @{ WindowStyle = 'Normal' } } else { @{ NoNewWindow = $true } }
    $process = Start-Process cmd.exe -ArgumentList "/d /c $cmd" @window -PassThru
    [void]$process.Handle
    if (!$process.WaitForExit($Minutes * 60000)) {
        cmd.exe /d /c "taskkill.exe /PID $($process.Id) /T /F >nul 2>&1"
        if ($Informative) { return }
        exit 2
    }
    $rc = $process.ExitCode
    if ($rc -eq 0 -and $Name -ne 'Build' -and !(Select-String -Path $log -Pattern 'Test run with [1-9]' -Quiet)) {
        $rc = 1
    }
    if ($null -eq $rc) { if ($Informative) { return } else { exit 2 } }
    $seconds = [int]$watch.Elapsed.TotalSeconds
    "$Name $seconds $rc" | Add-Content "C:\ci\$Run.txt" -Encoding ascii
    if ($rc -ne 0) {
        # The log shows display names. The report has the function names.
        $report = Get-Content "C:\ci\$Run-$Name-swift-testing.xml" -Raw -ErrorAction SilentlyContinue
        [regex]::Matches("$report", '\sname="([A-Za-z0-9_]{1,80})[^"]*"[^>]*>\s*<failure') |
            ForEach-Object { "Failed $($_.Groups[1].Value)" } | Select-Object -Unique -First 20 |
            Add-Content "C:\ci\$Run.txt" -Encoding ascii
        if (!$Informative) { exit 10 }
    }
}
Step Build @('build','--build-system','native','--build-tests','-j','4')
$test = @('test','--build-system','native','--skip-build','--xunit-output')
function TestTarget($Name, [string[]]$Extra) {
    Step $Name ($test + "C:\ci\$Run-$Name.xml" + '--filter' + $Name + $Extra)
}
TestTarget VersaillesPlatformTests
TestTarget VersaillesCoreTests
TestTarget VersaillesProvidersTests
TestTarget VersaillesRuntimeTests @('--skip','wordsThatKeepChangingNeverPayForADraft')
$env:SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH = '4'
TestTarget VersaillesWindowsTests @('--skip','WindowsPillTests')
$env:SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH = '64'
# The same list ci.yml skips on GitHub. These need a real Edge, Explorer or Paint
# and still fail now and then, so they run last and never change the verdict.
$realApps = 'reopeningBringsSettingsInFrontOfAnotherApp',
    'aFolderThatWindowsKnowsOpensInFront',
    'deletingAFileByNameSelectsIt',
    'endOfPageWithFocusOnTheBrowserButton',
    'firstResultLinkAlmostOffScreen',
    'goingToADuplicatedTabName',
    'theGateIsToldWhereALinkThatSendsGoes',
    'theTabsOfABrowserAreReadAndSearched',
    'oneClickOnAFileChoosesItWithoutOpeningIt'
TestTarget WindowsPillTests @($realApps | ForEach-Object { '--skip', $_ })
$only = @($realApps | ForEach-Object { '--filter', $_ })
try { Step RealAppsInformative ($test + "C:\ci\$Run-RealAppsInformative.xml" + $only) -Minutes 5 -Informative } catch { }
exit 0
