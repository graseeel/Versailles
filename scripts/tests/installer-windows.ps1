# Proves scripts\installer.iss on a real desktop: installs, updates with the app open and uninstalls, by its screens and in
# silence. It changes what is installed for whoever runs it, so it refuses to start where there is a Versailles already.
#
#   powershell -File scripts\tests\installer-windows.ps1 -Prepare    packs three versions from the build made for the tests
#   powershell -File scripts\tests\installer-windows.ps1             under four minutes; keep the hands off the mouse
#   powershell -File scripts\tests\installer-windows.ps1 -Refusals   only the computers it refuses: installs and deletes nothing
[CmdletBinding()]
param(
    [switch]$Prepare,
    [switch]$Refusals,
    [string]$ScratchPath = "",
    # The three installers, and the pictures and logs of the last run.
    [string]$Folder = ""
)

$ErrorActionPreference = "Stop"
$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
if (-not $ScratchPath) {
    $built = Join-Path $RepoRoot ".build\x86_64-unknown-windows-msvc\debug\VersaillesWinApp.exe"
    $ScratchPath = if (Test-Path $built) { Join-Path $RepoRoot ".build" } else { Join-Path (Split-Path $RepoRoot -Parent) "b" }
}
if (-not $Folder) { $Folder = Join-Path $ScratchPath "installer-test" }

if ($Prepare) {
    foreach ($n in 1..5) {
        & (Join-Path $RepoRoot "scripts\package-windows.ps1") -SkipBuild -Configuration debug -Compression none -Version "0.0.$n" `
            -ScratchPath $ScratchPath -StageDir "$Folder\stage" -OutDir $Folder
    }
    & (Join-Path $RepoRoot "scripts\package-windows.ps1") -SkipBuild -Configuration debug -Compression none -Version "0.0.6" -BreakApp `
        -ScratchPath $ScratchPath -StageDir "$Folder\stage" -OutDir $Folder
    # The same script as it would be for a Windows of the future and for another processor: this computer is refused by both.
    $iscc = @((Get-Command ISCC.exe -ErrorAction SilentlyContinue).Source, "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe",
        "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe", "$env:ProgramFiles\Inno Setup 6\ISCC.exe") | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
    foreach ($refused in @{ name = "windows"; define = "/DMyMinVersion=10.0.65535" }, @{ name = "processor"; define = "/DMyArchitectures=arm64" }) {
        & $iscc /Q $refused.define "/DStageDir=$Folder\stage" "/DOutDir=$Folder" "/DRepoRoot=$RepoRoot" /DMyCompression=none `
            "/FVersailles-Setup-refused-$($refused.name)" (Join-Path $RepoRoot "scripts\installer.iss")
        if ($LASTEXITCODE -ne 0) { throw "ISCC failed for the refused $($refused.name)." }
    }
    return
}

$App = "$env:LOCALAPPDATA\Programs\Versailles"
$Exe = "$App\Versailles.exe"
$Data = "$env:LOCALAPPDATA\Versailles"
$Plist = "$env:LOCALAPPDATA\Versailles.exe.plist"
$RunKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"
$SwitchKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run"
$InstalledKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\{9F4C2D8E-4E7B-4B9E-A5C7-7D4F12B3E109}_is1"
$Icon = [Environment]::GetFolderPath("Desktop") + "\Versailles.lnk"
$MenuIcon = [Environment]::GetFolderPath("Programs") + "\Versailles.lnk"

Add-Type -AssemblyName System.Drawing, System.Windows.Forms, UIAutomationClient, UIAutomationTypes
Add-Type @"
using System; using System.Collections.Generic; using System.Runtime.InteropServices; using System.Text;
public static class Win {
    delegate bool Each(IntPtr window, IntPtr unused);
    [StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] static extern bool EnumWindows(Each each, IntPtr unused);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr window, Each each, IntPtr unused);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassNameW(IntPtr window, StringBuilder text, int count);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr SendMessageTimeoutW(IntPtr window, uint message, IntPtr w, StringBuilder l, uint flags, uint timeout, out IntPtr result);
    [DllImport("user32.dll")] static extern bool PostMessageW(IntPtr window, uint message, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] static extern bool IsWindowEnabled(IntPtr window);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern int GetDlgCtrlID(IntPtr window);
    [DllImport("user32.dll")] static extern IntPtr GetParent(IntPtr window);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr FindWindowW(string kind, string title);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr window, out Rect rect);
    [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
    [DllImport("ntdll.dll")] static extern int NtSuspendProcess(IntPtr process);
    static string Kind(IntPtr window) { var text = new StringBuilder(256); GetClassNameW(window, text, 256); return text.ToString(); }
    static List<IntPtr> Of(Action<Each> list, string kind) {
        var found = new List<IntPtr>();
        list((window, unused) => { if (IsWindowVisible(window) && (kind == null || Kind(window) == kind)) found.Add(window); return true; });
        return found;
    }
    public static IntPtr[] Shown(string kind) { return Of(each => EnumWindows(each, IntPtr.Zero), kind).ToArray(); }
    public static IntPtr[] Inside(IntPtr window, string kind) { return Of(each => EnumChildWindows(window, each, IntPtr.Zero), kind).ToArray(); }
    public static bool Exists(string kind) { return FindWindowW(kind, null) != IntPtr.Zero; }
    public static bool IsFront(IntPtr window) { return window != IntPtr.Zero && GetForegroundWindow() == window; }
    public static string Text(IntPtr window) {
        var text = new StringBuilder(8192); IntPtr result;
        SendMessageTimeoutW(window, 0x000D, (IntPtr)8192, text, 2, 1000, out result);
        return text.ToString();
    }
    public static int Id(IntPtr control) { return GetDlgCtrlID(control); }
    public static bool IsOn(IntPtr control) { return IsWindowEnabled(control); }
    public static void Press(IntPtr button) { PostMessageW(GetParent(button), 0x0111, (IntPtr)(GetDlgCtrlID(button) & 0xFFFF), button); }
    public static void Choose(IntPtr taskDialog, int id) { PostMessageW(taskDialog, 0x0466, (IntPtr)id, IntPtr.Zero); }
    public static void Close(string kind) { PostMessageW(FindWindowW(kind, null), 0x0010, IntPtr.Zero, IntPtr.Zero); }
    public static Rect Place(IntPtr window) { Rect rect; GetWindowRect(window, out rect); return rect; }
    public static void Freeze(IntPtr process) { NtSuspendProcess(process); }
    public static void SeePixels() { SetProcessDPIAware(); }
}
"@
[Win]::SeePixels()

$clock = [Diagnostics.Stopwatch]::StartNew()
$script:failures = 0
$script:pictures = 0
function Say([string]$text) { Write-Output ("{0,6:n1}  {1}" -f $clock.Elapsed.TotalSeconds, $text) }
function Check([string]$what, $isTrue) {
    if ($isTrue) { Say "ok     $what" } else { $script:failures++; Say "FAILED $what"; Take-Picture "failed" }
}
function Wait-For([scriptblock]$what, [double]$seconds = 20) {
    $until = $clock.Elapsed.TotalSeconds + $seconds
    do {
        $found = & $what
        if ($found) { return $found }
        Start-Sleep -Milliseconds 50
    } while ($clock.Elapsed.TotalSeconds -lt $until)
    return $null
}

# The windows of the app itself keep out of every picture of the screen.
function Take-Picture([string]$name) {
    $script:pictures++
    $area = [Windows.Forms.Screen]::PrimaryScreen.Bounds
    $picture = New-Object Drawing.Bitmap $area.Width, $area.Height
    $drawing = [Drawing.Graphics]::FromImage($picture)
    $drawing.CopyFromScreen($area.Location, [Drawing.Point]::Empty, $area.Size)
    $picture.Save(("{0}\pictures\{1:00}-{2}.png" -f $Folder, $script:pictures, $name))
    $drawing.Dispose(); $picture.Dispose()
}

# ---- The app

function Get-App { Get-Process Versailles -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $Exe } }
function Test-IsOpen { [Win]::Exists("VersaillesTray") }
function Get-Version { "$(Get-Content "$App\version.txt" -ErrorAction SilentlyContinue)".Trim() }
function Get-OnTheScreen { (@("VersaillesInvocationBar", "VersaillesSettingsWindow") | Where-Object { [Win]::Shown($_).Count }) -join " " }
function Test-IsInFront([string]$kind) { $window = [Win]::Shown($kind) | Select-Object -First 1; $window -and [Win]::IsFront($window) }
function Wait-ForTheApp { [bool](Wait-For { Test-IsOpen }) }
# It decides what to show right after it opens.
function Test-ShowsNothing { Start-Sleep -Milliseconds 1500; (Test-IsOpen) -and -not (Get-OnTheScreen) }
function Close-App { [Win]::Close("VersaillesTray"); if (-not (Wait-For { -not (Get-App) } 10)) { throw "The app did not close." } }
function Get-StartWithWindows { (Get-ItemProperty $RunKey -ErrorAction SilentlyContinue).Versailles }
function Test-Key([string]$name) { [bool](cmdkey /list | Select-String -SimpleMatch "target=$name") }

# ---- The screens of the installer

function Start-Setup([int]$n, [string]$arguments) { Start-Process "$Folder\Versailles-Setup-0.0.$n.exe" "$arguments /LOG=`"$Folder\setup-$($script:pictures).log`"" -PassThru }

# Goes on as the person would, up to the end or to the page that says `$until`. Gives what each page said.
function Step-Through([string]$name, [string]$until = "") {
    $pages = @(); $last = ""
    $form = Wait-For { [Win]::Shown("TWizardForm") | Select-Object -First 1 } 40
    if (-not $form) { throw "The installer did not come." }
    while ([Win]::Shown("TWizardForm") -contains $form) {
        $button = [Win]::Inside($form, "TNewButton") | Where-Object { [Win]::IsOn($_) -and ([Win]::Text($_) -replace "&", "") -match "^(Next|Avan|Install|Instalar|Finish|Concluir)" } | Select-Object -First 1
        $accept = [Win]::Inside($form, "TNewRadioButton") | Where-Object { ([Win]::Text($_) -replace "&", "") -match "^(I accept|Eu aceito)" } | Select-Object -First 1
        $page = (@("TNewStaticText", "TNewMemo", "TRichEditViewer") | ForEach-Object { [Win]::Inside($form, $_) } | ForEach-Object { [Win]::Text($_) }) -join " | "
        if (-not $button -and $accept) { [Win]::Press($accept); Start-Sleep -Milliseconds 100; continue }
        if ($button -and $page -ne $last) {
            $last = $page; $pages += $page
            Start-Sleep -Milliseconds 150
            Take-Picture "$name-$($pages.Count)"
            if ($until -and $page -match $until) { return $pages }
            [Win]::Press($button)
        }
        Start-Sleep -Milliseconds 50
    }
    return $pages
}
function Stop-Setup {
    $form = [Win]::Shown("TWizardForm") | Select-Object -First 1
    [Win]::Press(([Win]::Inside($form, "TNewButton") | Where-Object { [Win]::Id($_) -eq 2 -or ([Win]::Text($_) -replace "&", "") -match "^Cancel" } | Select-Object -First 1))
    Answer-Dialog 6 "cancel" | Out-Null
    if (-not (Wait-For { -not [Win]::Shown("TWizardForm").Count })) { throw "The installer did not leave." }
}
function Wait-ForDialog([double]$seconds = 20) { Wait-For { [Win]::Shown("#32770") | Where-Object { [Win]::Text($_) -match "Versailles|Setup" } | Select-Object -First 1 } $seconds }
function Read-Dialog($dialog) {
    $all = [Windows.Automation.AutomationElement]::FromHandle($dialog).FindAll("Descendants", [Windows.Automation.Condition]::TrueCondition)
    (@($all) | ForEach-Object { $_.Current.Name } | Where-Object { $_ } | Select-Object -Unique) -join " | "
}
# Gives what it said. `$id` as in `IDYES` (6), `IDNO` (7) and `IDCANCEL` (2).
function Answer-Dialog([int]$id, [string]$name) {
    $dialog = Wait-ForDialog
    if (-not $dialog) { throw "The question did not come: $name" }
    Start-Sleep -Milliseconds 200
    $said = Read-Dialog $dialog
    Take-Picture $name
    if ([Win]::Inside($dialog, "DirectUIHWND").Count) { [Win]::Choose($dialog, $id) }
    else {
        $buttons = [Win]::Inside($dialog, "Button")
        $one = $buttons | Where-Object { [Win]::Id($_) -eq $id } | Select-Object -First 1
        if (-not $one) { $one = $buttons | Select-Object -First 1 }
        [Win]::Press($one)
    }
    if (-not (Wait-For { [Win]::Shown("#32770") -notcontains $dialog } 5)) { throw "The question did not leave: $name" }
    return $said
}
function Start-Uninstall([string]$arguments) { Start-Process "$App\unins000.exe" "$arguments /LOG=`"$Folder\uninstall-$($script:pictures).log`"" }
function Test-IsGone { -not (Test-Path $App) -and -not (Test-Path $InstalledKey) }
function Install-InSilence([int]$n, [string]$arguments = "") {
    $setup = Start-Setup $n "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART $arguments"
    # Without having asked for this, there is no exit code later.
    [void]$setup.Handle
    if (-not $setup.WaitForExit(60000)) { throw "The installer did not leave." }
    $setup.ExitCode
}

# ---- What the app would have left

function New-Settings {
    New-Item -ItemType Directory $Data -Force | Out-Null
    # One on this computer, where nobody answers: no key, and nothing goes out.
    '{"version":1,"providers":[{"id":"prova","type":"openAICompatible","capabilities":["textInput","textGeneration"],"priority":85,"enabled":true,"baseURL":"http://127.0.0.1:9/v1","model":"prova","options":{}}]}' |
        Set-Content "$Data\providers.json" -Encoding ascii
}
function New-Leftovers {
    New-Item -ItemType Directory "$Data\Voices\prova" -Force | Out-Null
    [IO.File]::WriteAllBytes("$Data\Voices\prova\voice.bin", (New-Object byte[] 12000000))
    if (-not (Test-Path $Plist)) { Set-Content $Plist "" -Encoding ascii }
    # Made up. The second is of another program.
    cmdkey /generic:dev.versailles.secrets/provider.prova /user:prova /pass:inventada | Out-Null
    cmdkey /generic:dev.versailles.secretsother/provider.prova /user:prova /pass:inventada | Out-Null
}

# Before the look for a Versailles here: a refused installer touches nothing, and nothing is pressed but the OK of its message.
# The patterns leave the accented words out: Windows PowerShell does not read them from this file.
function Test-Refusals {
    New-Item -ItemType Directory "$Folder\pictures" -Force | Out-Null
    $says = @{ brazilianportuguese = "O Versailles precisa do Windows 10 vers.*1709.*Intel ou AMD de 64 bits.*Windows 11"
        english = "Versailles needs Windows 10 version 1709 or later.*64-bit Intel or AMD processor.*Windows 11" }
    foreach ($case in @("windows", "brazilianportuguese"), @("windows", "english"), @("processor", "brazilianportuguese"), @("processor", "english")) {
        $kind, $language = $case
        $sentence = $says[$language]
        $setup = Start-Process "$Folder\Versailles-Setup-refused-$kind.exe" "/LANG=$language" -PassThru
        $dialog = Wait-For { [Win]::Shown("#32770") | Where-Object { (Read-Dialog $_) -match $sentence } | Select-Object -First 1 } 30
        Check "another $kind is refused in $language, saying what it takes" $dialog
        if ($dialog) {
            Take-Picture "refused-$kind-$language"
            [Win]::Press(([Win]::Inside($dialog, "Button") | Select-Object -First 1))
            Check "and the installer leaves" (Wait-For { $setup.HasExited } 10)
        } elseif ([Win]::Shown("TWizardForm").Count) { Stop-Setup }
        # A wrong message stays on the screen; only what this started is ended.
        if (-not $setup.HasExited) { taskkill /f /t /pid $setup.Id | Out-Null }
    }
}
if ($Refusals) {
    Test-Refusals
    Say "$(if ($script:failures) { "$($script:failures) failed" } else { 'all proved' })"
    exit $script:failures
}

if ((Test-Path $App) -or (Test-Path $Data) -or (Test-Path $Plist) -or (Test-Path $InstalledKey) -or (Get-StartWithWindows) -or (Test-Key "dev.versailles.secrets") -or (Test-IsOpen)) {
    throw "There is a Versailles here already, or something of one. Nothing was touched."
}
Remove-Item "$Folder\pictures", "$Folder\*.log" -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory "$Folder\pictures" -Force | Out-Null

try {
    Say "-- refused on a computer that cannot run it"
    Test-Refusals

    Say "-- installed for the first time, by its screens"
    Start-Setup 1 "/LANG=brazilianportuguese /TASKS=desktopicon,autostart" | Out-Null
    $pages = @(Step-Through "install")
    Say "       pages: $($pages.Count)"
    Check "goes straight to Install and then to Finish, with no license or choices" ($pages.Count -eq 2 -and $pages[0] -match "Clique em Instalar" -and $pages[1] -match "Clique em Concluir" -and -not ($pages -match "licen|I accept|Eu aceito"))
    Check "opens at the end and shows what is missing, in front" ((Wait-For { (Get-OnTheScreen) -eq "VersaillesSettingsWindow" -and (Test-IsInFront "VersaillesSettingsWindow") }))
    Check "starts with Windows without showing itself" ((Get-StartWithWindows) -eq "`"$Exe`" --quiet")
    Check "has its two icons" ((Test-Path $Icon) -and (Test-Path $MenuIcon))
    Close-App
    New-Settings
    Start-Process $Exe
    Check "set up, opened by its icon, shows the bar" ((Wait-For { (Get-OnTheScreen) -eq "VersaillesInvocationBar" }))
    Start-Process $Exe
    Check "a second click brings Settings in front" ((Wait-For { (Test-IsInFront "VersaillesSettingsWindow") }))
    Close-App
    Start-Process $Exe "--quiet"
    Check "opened with Windows, shows nothing" ((Wait-ForTheApp) -and (Test-ShowsNothing))

    Say "-- updated with the app open, by its screens"
    $before = (Get-App).Id
    Start-Setup 2 | Out-Null
    $pages = @(Step-Through "update-cancelled" "will close to update")
    Check "the first page already says that the app will close" ($pages.Count -eq 1 -and $pages[0] -match "will close to update")
    Stop-Setup
    Check "given up, the app stays open as it was" ((Get-App).Id -eq $before -and (Get-Version) -eq "0.0.1")
    Start-Setup 2 | Out-Null
    $pages = @(Step-Through "update")
    Say "       pages: $($pages.Count)"
    Check "closes the app, installs and opens it again" ((Wait-ForTheApp) -and (Get-App).Id -ne $before -and (Get-Version) -eq "0.0.2")
    Check "with the bar on the screen" ((Wait-For { (Get-OnTheScreen) -eq "VersaillesInvocationBar" }))

    Say "-- updated with the app open, in silence"
    Remove-Item $Icon
    Remove-ItemProperty $RunKey Versailles
    $before = (Get-App).Id; $start = $clock.Elapsed.TotalSeconds
    $code = Install-InSilence 3
    Check "comes back by itself ($code)" ($code -eq 0 -and (Wait-ForTheApp) -and (Get-App).Id -ne $before -and (Get-Version) -eq "0.0.3")
    Say ("       {0:n1} s from open to open" -f ($clock.Elapsed.TotalSeconds - $start))
    Check "without showing itself" (Test-ShowsNothing)
    Check "the icon thrown away and the start turned off do not come back" (-not (Test-Path $Icon) -and -not (Get-StartWithWindows))
    $before = (Get-App).Id
    [Win]::Freeze((Get-App).Handle)
    $code = Install-InSilence 3
    Check "one that does not answer is ended, and comes back ($code)" ($code -eq 0 -and (Wait-ForTheApp) -and (Get-App).Id -ne $before)
    Close-App
    $code = Install-InSilence 3
    Check "closed, it stays closed ($code)" ($code -eq 0 -and -not (Wait-For { Get-App } 1.5))
    $code = Install-InSilence 3 "/reopen=1"
    Check "closed, it opens when that was asked for ($code)" ($code -eq 0 -and (Wait-ForTheApp))

    Say "-- the app looks for a version on this computer, and refuses what is not ours"
    Close-App
    $feedDir = Join-Path $Folder "feed"
    New-Item -ItemType Directory $feedDir -Force | Out-Null
    $openssl = Get-Command openssl -ErrorAction SilentlyContinue
    if (-not $openssl) { $openssl = Get-Command "C:\Program Files\Git\usr\bin\openssl.exe" -ErrorAction SilentlyContinue }
    if (-not $openssl) { throw "openssl is needed to sign a test version, and was not found." }
    $key = Join-Path $feedDir "test.pem"
    # It tells what it does where Windows PowerShell looks for errors.
    function Invoke-OpenSsl {
        $ErrorActionPreference = "Continue"
        & $openssl.Source @args 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "openssl $($args[0]) failed ($LASTEXITCODE)." }
    }
    Invoke-OpenSsl ecparam -name prime256v1 -genkey -noout -out $key
    $pubDer = Join-Path $feedDir "pub.der"
    Invoke-OpenSsl ec -in $key -pubout -outform DER -out $pubDer
    $pubBytes = [IO.File]::ReadAllBytes($pubDer)
    $xy = ($pubBytes[($pubBytes.Length-64)..($pubBytes.Length-1)] | ForEach-Object { $_.ToString("x2") }) -join ""
    $pubFile = Join-Path $feedDir "public.hex"
    Set-Content $pubFile $xy -Encoding ascii
    function Write-Feed([string]$version, [string]$setup, [string]$digest, [switch]$BadSig, [switch]$Old) {
        $name = "Versailles-Setup-$version.exe"
        Copy-Item $setup (Join-Path $feedDir $name) -Force
        $shaFile = Join-Path $feedDir "$name.sha256"
        Set-Content $shaFile "$digest  $name" -Encoding ascii
        $sig = Join-Path $feedDir "$name.sha256.sig"
        if ($BadSig) { Set-Content $sig "not-a-signature" -Encoding ascii }
        else { Invoke-OpenSsl dgst -sha256 -sign $key -out $sig $shaFile }
        $size = (Get-Item (Join-Path $feedDir $name)).Length
        $json = @"
{"tag_name":"v$version","assets":[
 {"name":"$name","size":$size,"digest":null,"browser_download_url":"file:///$($feedDir.Replace('\','/'))/$name"},
 {"name":"$name.sha256","size":90,"browser_download_url":"file:///$($feedDir.Replace('\','/'))/$name.sha256"},
 {"name":"$name.sha256.sig","size":80,"browser_download_url":"file:///$($feedDir.Replace('\','/'))/$name.sha256.sig"}]}
"@
        $feed = Join-Path $feedDir "feed.json"
        Set-Content $feed $json -Encoding ascii
        return $feed
    }
    function Sha256([string]$path) {
        (Get-FileHash $path -Algorithm SHA256).Hash.ToLower()
    }
    Install-InSilence 3 "/reopen=1" | Out-Null
    [void](Wait-ForTheApp)
    $setup4 = Join-Path $Folder "Versailles-Setup-0.0.4.exe"
    $feed = Write-Feed "0.0.4" $setup4 (Sha256 $setup4)
    Close-App
    Start-Process $Exe -ArgumentList @("--quiet", "--update-feed", $feed, "--update-key", $pubFile)
    Check "looks with a local list" ((Wait-ForTheApp))
    $updateMarker = Join-Path $env:LOCALAPPDATA "Versailles\update-folder"
    $updateRoot = Join-Path (Split-Path $updateMarker -Parent) (Get-Content $updateMarker -Raw).Trim()
    function Test-Ready([string]$version) {
        Test-Path (Join-Path $updateRoot "ready\Versailles-Setup-$version.exe")
    }
    # The old one follows the installer from its copy, up to the end.
    function Test-IsUpdating { [bool](Get-Process Versailles, "Versailles-Setup-*" -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$updateRoot*" }) }
    Check "brings the signed installer" ((Wait-For { Test-Ready "0.0.4" } 90))
    $before = Get-Version
    Close-App
    Check "closed from outside, the version stays" ((Get-Version) -eq $before)
    Start-Process $Exe -ArgumentList @("--quiet", "--update-feed", $feed, "--update-key", $pubFile, "--update-quit-when-ready")
    Check "Sair puts the new version in, and it stays closed" ((Wait-For { (Get-Version) -eq "0.0.4" -and -not (Get-App) -and -not (Test-IsUpdating) } 90) -and -not (Wait-For { Get-App } 1.5))

    Say "-- a file that was changed, a wrong signature, an older version, a download cut, a version that does not open"
    $feed = Write-Feed "0.0.5" (Join-Path $Folder "Versailles-Setup-0.0.5.exe") (Sha256 (Join-Path $Folder "Versailles-Setup-0.0.5.exe"))
    $tampered = Join-Path $feedDir "Versailles-Setup-0.0.5.exe"
    $bytes = [IO.File]::ReadAllBytes($tampered); $bytes[0] = $bytes[0] -bxor 0xff; [IO.File]::WriteAllBytes($tampered, $bytes)
    Start-Process $Exe -ArgumentList @("--quiet", "--update-feed", $feed, "--update-key", $pubFile)
    Start-Sleep 8
    Check "a changed file is not kept" (-not (Test-Ready "0.0.5"))
    Check "the version stays" ((Get-Version) -eq "0.0.4")
    Close-App

    $feed = Write-Feed "0.0.5" (Join-Path $Folder "Versailles-Setup-0.0.5.exe") (Sha256 (Join-Path $Folder "Versailles-Setup-0.0.5.exe")) -BadSig
    Start-Process $Exe -ArgumentList @("--quiet", "--update-feed", $feed, "--update-key", $pubFile)
    Start-Sleep 8
    Check "a wrong signature is refused" ((Get-Version) -eq "0.0.4" -and -not (Test-Ready "0.0.5"))
    Close-App

    $feed = Write-Feed "0.0.3" (Join-Path $Folder "Versailles-Setup-0.0.3.exe") (Sha256 (Join-Path $Folder "Versailles-Setup-0.0.3.exe"))
    Start-Process $Exe -ArgumentList @("--quiet", "--update-feed", $feed, "--update-key", $pubFile)
    Start-Sleep 8
    Check "an older version is not offered as ready" ((Get-Version) -eq "0.0.4" -and -not (Test-Ready "0.0.3"))
    Close-App

    # A download cut in the middle: the file never becomes ready.
    $feed = Write-Feed "0.0.5" (Join-Path $Folder "Versailles-Setup-0.0.5.exe") (Sha256 (Join-Path $Folder "Versailles-Setup-0.0.5.exe"))
    $cut = Join-Path $feedDir "Versailles-Setup-0.0.5.exe"
    $bytes = [IO.File]::ReadAllBytes($cut)
    [IO.File]::WriteAllBytes($cut, $bytes[0..([Math]::Max(0, $bytes.Length / 2))])
    Start-Process $Exe -ArgumentList @("--quiet", "--update-feed", $feed, "--update-key", $pubFile)
    Start-Sleep 8
    Check "a download cut in the middle is not kept" (-not (Test-Ready "0.0.5"))
    Close-App

    Say "-- a later version still goes in, and restarted by the person the app comes back by itself"
    $feed = Write-Feed "0.0.5" (Join-Path $Folder "Versailles-Setup-0.0.5.exe") (Sha256 (Join-Path $Folder "Versailles-Setup-0.0.5.exe"))
    Start-Process $Exe -ArgumentList @("--quiet", "--update-feed", $feed, "--update-key", $pubFile, "--update-restart-when-ready")
    [void](Wait-ForTheApp)
    [void](Wait-For { -not (Test-IsOpen) } 90); $start = $clock.Elapsed.TotalSeconds
    Check "0.0.5 goes in and opens" ((Wait-For { (Get-Version) -eq "0.0.5" -and (Test-IsOpen) } 90))
    Say ("       {0:n1} s from closed to open" -f ($clock.Elapsed.TotalSeconds - $start))
    [void](Wait-For { -not (Test-IsUpdating) } 30)
    Close-App

    Say "-- a signed installer whose app is broken on purpose brings the old one back"
    $broken = Join-Path $Folder "Versailles-Setup-0.0.6.exe"
    $feed = Write-Feed "0.0.6" $broken (Sha256 $broken)
    Start-Process $Exe -ArgumentList @("--quiet", "--update-feed", $feed, "--update-key", $pubFile, "--update-restart-when-ready")
    Check "the broken version goes in" ((Wait-For { (Get-Version) -eq "0.0.6" } 90))
    $start = $clock.Elapsed.TotalSeconds
    Check "it goes back to 0.0.5 and opens" ((Wait-For { (Test-Path "$Exe") -and (Get-Version) -eq "0.0.5" -and (Test-IsOpen) } 120))
    Say ("       {0:n1} s from the broken one to the old one open" -f ($clock.Elapsed.TotalSeconds - $start))
    [void](Wait-For { -not (Test-IsUpdating) } 30)
    Check "the broken version is not offered as ready again" (-not (Test-Ready "0.0.6"))
    Close-App
    Start-Process $Exe -ArgumentList @("--quiet", "--update-feed", $feed, "--update-key", $pubFile)
    [void](Wait-ForTheApp)
    Start-Sleep 8
    Check "the broken version is not downloaded again" ((Get-Version) -eq "0.0.5" -and -not (Test-Ready "0.0.6"))
    Close-App

    Say "-- uninstalled by its screens, in the language it was installed in"
    New-Leftovers
    Set-ItemProperty $RunKey Versailles "`"$Exe`" --quiet"
    $before = (Get-App).Id
    Start-Uninstall
    Answer-Dialog 6 "uninstall-sure" | Out-Null
    $said = Answer-Dialog 2 "uninstall-question"
    Say "       $said"
    Check "asks about the voices, the settings and the keys, with the size" ($said -match "12 MB")
    Check "given up, nothing changes" (-not (Wait-ForDialog 1) -and (Get-App).Id -eq $before -and (Test-Path $InstalledKey) -and (Test-Key "dev.versailles.secrets/provider.prova"))
    Start-Uninstall
    Answer-Dialog 6 "uninstall-keep-sure" | Out-Null
    Answer-Dialog 6 "uninstall-keep-question" | Out-Null
    Answer-Dialog 1 "uninstall-keep-done" | Out-Null
    Check "closes the app and takes it away" ((Wait-For { (Test-IsGone) -and -not (Get-App) }) -and -not (Test-Path $MenuIcon) -and -not (Get-StartWithWindows))
    Check "keeps the data when that is the answer" ((Test-Path "$Data\Voices\prova\voice.bin") -and (Test-Path "$Data\providers.json") -and (Test-Path $Plist) -and (Test-Key "dev.versailles.secrets/provider.prova"))

    Say "-- installed again in English, and everything deleted"
    $code = Install-InSilence 3 "/LANG=english /TASKS=desktopicon,autostart /reopen=1"
    Check "installs in silence with what was asked ($code)" ($code -eq 0 -and (Wait-ForTheApp) -and (Test-Path $Icon) -and (Get-StartWithWindows))
    Start-Uninstall
    Answer-Dialog 6 "erase-sure" | Out-Null
    Say "       $(Answer-Dialog 7 "erase-question")"
    Answer-Dialog 1 "erase-done" | Out-Null
    Check "leaves nothing" ((Wait-For { (Test-IsGone) -and -not (Get-App) }) -and -not (Test-Path $Data) -and -not (Test-Path $Plist) -and -not (Test-Path $Icon) -and -not (Get-StartWithWindows) -and -not (Test-Key "dev.versailles.secrets/provider.prova"))
    Check "leaves what is of another program" (Test-Key "dev.versailles.secretsother/provider.prova")

    Say "-- uninstalled in silence"
    foreach ($erases in $false, $true) {
        Install-InSilence 3 "/reopen=1" | Out-Null
        New-Settings; New-Leftovers
        [void](Wait-ForTheApp)
        Start-Uninstall ("/VERYSILENT /SUPPRESSMSGBOXES /NORESTART" + $(if ($erases) { " /erase=1" }))
        $gone = Wait-For { (Test-IsGone) -and -not (Get-App) -and -not (Get-Process _iu14D2N*, _unins* -ErrorAction SilentlyContinue) }
        $left = @((Test-Path "$Data\Voices\prova\voice.bin"), (Test-Path $Plist), (Test-Key "dev.versailles.secrets/provider.prova"))
        Check "$(if ($erases) { 'deletes the data only when told to' } else { 'keeps the data' })" ($gone -and -not ($left -contains $erases))
    }
} catch {
    $script:failures++
    Say "STOPPED $_ at line $($_.InvocationInfo.ScriptLineNumber)"
    Take-Picture "stopped"
} finally {
    # Whatever happened, the machine is left as it was.
    Get-Process "Versailles-Setup-0.0.*", unins000, "_iu14D2N*", "_unins*" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Get-App | Stop-Process -Force -ErrorAction SilentlyContinue
    if (Test-Path "$App\unins000.exe") {
        Start-Uninstall "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART"
        [void](Wait-For { Test-IsGone })
    }
    Remove-Item $Data, $Plist, $Icon -Recurse -Force -ErrorAction SilentlyContinue
    cmdkey /delete:dev.versailles.secrets/provider.prova | Out-Null
    cmdkey /delete:dev.versailles.secretsother/provider.prova | Out-Null
    $left = @($App, $Data, $Plist, $InstalledKey, $Icon, $MenuIcon) | Where-Object { Test-Path $_ }
    if ($left -or (Get-StartWithWindows) -or (Get-App)) { Say "LEFT BEHIND $left" }
}
Say "$(if ($script:failures) { "$($script:failures) failed" } else { 'all proved' })"
exit $script:failures
