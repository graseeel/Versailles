# Bateria de pedidos de verdade no Windows (frente 13, parte 1).
# Monta a cena, faz o pedido pelo modo de teste do app (--agent-test-command),
# espera terminar, tira a foto (o proprio app grava before/after.png) e confere
# o resultado lendo a janela, a arvore de acessibilidade ou o arquivo -- nunca
# so a palavra do app. No fim deixa a maquina como estava.
#
# Uso na maquina Windows (via tela, um por vez):
#   bash /c/ferramentas/fila.sh tela labrouste powershell.exe -ExecutionPolicy Bypass -File scripts/windows/bateria/bateria.ps1 -Only rola-baixo,hora
# Sem -Only roda todos os pedidos sem modelo. -WithModel inclui os que precisam
# de modelo/chaves (outra maquina). Um pedido com "script" roda com o provedor
# roteirizado (sem rede, sem chave): ver roteiros/.
[CmdletBinding()]
param(
    [string]$Pedidos = "",
    [string]$Only = "",
    [switch]$WithModel,
    [string]$AppExe = "",
    [string]$OutRoot = "C:\a\labrouste\bateria-out"
)
$ErrorActionPreference = "Continue"
$here = $PSScriptRoot
if (-not $Pedidos) { $Pedidos = Join-Path $here "pedidos.json" }
$pagesDir = Join-Path $here "paginas"

Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Windows.Forms
Add-Type -Namespace Bat -Name Win32 -MemberDefinition @'
[DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
[DllImport("user32.dll")] public static extern bool IsZoomed(IntPtr h);
[DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
[DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, System.Text.StringBuilder s, int n);
[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
[DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
[DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
[DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, uint d, IntPtr e);
[DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
public delegate bool EnumProc(IntPtr h, IntPtr l);
public struct RECT { public int Left, Top, Right, Bottom; }
'@

function Get-ProcessNameOf([int]$ProcessId) {
    $p = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
    if ($p) { return $p.ProcessName }
    return ""
}

function Get-WindowSnapshot {
    $list = New-Object System.Collections.Generic.List[object]
    $cb = [Bat.Win32+EnumProc]{
        param($h, $l)
        if ([Bat.Win32]::IsWindowVisible($h)) {
            $sb = New-Object System.Text.StringBuilder 512
            [void][Bat.Win32]::GetWindowText($h, $sb, 512)
            $title = $sb.ToString()
            if ($title) {
                $pid32 = [uint32]0
                [void][Bat.Win32]::GetWindowThreadProcessId($h, [ref]$pid32)
                $list.Add([pscustomobject]@{ Hwnd = $h; Pid = [int]$pid32; Title = $title; Process = (Get-ProcessNameOf ([int]$pid32)) })
            }
        }
        return $true
    }
    [void][Bat.Win32]::EnumWindows($cb, [IntPtr]::Zero)
    return $list
}

function Find-Exe {
    if ($AppExe -and (Test-Path $AppExe)) { return $AppExe }
    $repo = (Resolve-Path (Join-Path $here "..\..\..\..")).Path
    $cands = @(
        (Join-Path $repo "..\b\x86_64-unknown-windows-msvc\debug\VersaillesWinApp.exe"),
        "C:\a\labrouste\b\x86_64-unknown-windows-msvc\debug\VersaillesWinApp.exe"
    )
    foreach ($c in $cands) { if (Test-Path $c) { return $c } }
    $found = Get-ChildItem "C:\a\*\b\x86_64-unknown-windows-msvc\debug\VersaillesWinApp.exe" -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($found) { return $found.FullName }
    throw "VersaillesWinApp.exe nao encontrado (passe -AppExe). Rode win.sh compilar antes."
}

function Prepare-Path([string]$Exe) {
    $dirs = @((Split-Path $Exe -Parent))
    $rt = Join-Path $env:LOCALAPPDATA "Programs\Swift\Runtimes"
    if (Test-Path $rt) {
        Get-ChildItem $rt -Directory -ErrorAction SilentlyContinue | ForEach-Object {
            $bin = Join-Path $_.FullName "usr\bin"
            if (Test-Path (Join-Path $bin "Foundation.dll")) { $dirs += $bin }
        }
    }
    $env:PATH = ($dirs -join ";") + ";" + $env:PATH
}

function Focus-Window([IntPtr]$Hwnd) {
    [void][Bat.Win32]::SetForegroundWindow($Hwnd)
    Start-Sleep -Milliseconds 300
}

function Click-WindowCenter([IntPtr]$Hwnd) {
    $r = New-Object Bat.Win32+RECT
    if ([Bat.Win32]::GetWindowRect($Hwnd, [ref]$r)) {
        [void][Bat.Win32]::SetCursorPos([int](($r.Left + $r.Right) / 2), [int](($r.Top + $r.Bottom) / 2))
        Start-Sleep -Milliseconds 150
        [Bat.Win32]::mouse_event(0x0002, 0, 0, 0, [IntPtr]::Zero)
        [Bat.Win32]::mouse_event(0x0004, 0, 0, 0, [IntPtr]::Zero)
        Start-Sleep -Milliseconds 300
    }
}

function Wait-Window([string]$Process, [string]$TitlePart, [int]$TimeoutSec = 15) {
    $until = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $until) {
        $wins = @(Get-WindowSnapshot | Where-Object { $_.Process -eq $Process -and (!$TitlePart -or $_.Title -like "*$TitlePart*") })
        if ($wins.Count -gt 0) { return $wins[0] }
        Start-Sleep -Milliseconds 400
    }
    return $null
}

function Get-UiaTextOfWindow([IntPtr]$Hwnd) {
    try {
        $root = [System.Windows.Automation.AutomationElement]::FromHandle($Hwnd)
        $doc = $root.FindFirst([System.Windows.Automation.TreeScope]::Descendants,
            (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::Document)))
        $targets = @()
        if ($doc) { $targets += $doc }
        $edits = $root.FindAll([System.Windows.Automation.TreeScope]::Descendants,
            (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::Edit)))
        foreach ($e in $edits) { $targets += $e }
        foreach ($t in $targets) {
            $vp = $null
            if ($t.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$vp)) { return $vp.Current.Value }
            $tp = $null
            if ($t.TryGetCurrentPattern([System.Windows.Automation.TextPattern]::Pattern, [ref]$tp)) { return $tp.DocumentRange.GetText(8000) }
        }
    } catch { }
    return $null
}

function Get-EdgeTabs([IntPtr]$Hwnd) {
    $tabs = @()
    try {
        $root = [System.Windows.Automation.AutomationElement]::FromHandle($Hwnd)
        $items = $root.FindAll([System.Windows.Automation.TreeScope]::Descendants,
            (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::TabItem)))
        foreach ($it in $items) {
            $sel = $false
            $sp = $null
            if ($it.TryGetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern, [ref]$sp)) { $sel = $sp.Current.IsSelected }
            $tabs += [pscustomobject]@{ Title = $it.Current.Name; Selected = $sel }
        }
    } catch { }
    return $tabs
}

function Get-ScrollPercent([IntPtr]$Hwnd) {
    try {
        $root = [System.Windows.Automation.AutomationElement]::FromHandle($Hwnd)
        $docs = $root.FindAll([System.Windows.Automation.TreeScope]::Descendants,
            (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::Document)))
        foreach ($d in $docs) {
            $sp = $null
            if ($d.TryGetCurrentPattern([System.Windows.Automation.ScrollPattern]::Pattern, [ref]$sp)) {
                $v = $sp.Current.VerticalScrollPercent
                if ($v -ge 0) { return [double]$v }
            }
        }
    } catch { }
    return $null
}

function Foreground-Window {
    $h = [Bat.Win32]::GetForegroundWindow()
    $pid32 = [uint32]0
    [void][Bat.Win32]::GetWindowThreadProcessId($h, [ref]$pid32)
    return [pscustomobject]@{ Hwnd = $h; Pid = [int]$pid32; Process = (Get-ProcessNameOf ([int]$pid32)) }
}

$exe = Find-Exe
Prepare-Path $exe
$data = Get-Content $Pedidos -Encoding UTF8 -Raw | ConvertFrom-Json
$stamp = Get-Date -Format "yyyyMMdd-HHmmss"
$runRoot = Join-Path $OutRoot $stamp
New-Item -ItemType Directory -Force -Path $runRoot | Out-Null
Write-Host "bateria: $exe"
Write-Host "saida: $runRoot"

$results = New-Object System.Collections.Generic.List[object]

foreach ($entry in $data.pedidos) {
    $id = $entry.id
    $onlyList = @($Only -split '[,\s]+' | Where-Object { $_ })
    if ($onlyList.Count -gt 0 -and $onlyList -notcontains $id) { continue }
    $scriptFile = $entry.script
    if ($entry.needsModel -and -not $WithModel -and -not $scriptFile) {
        Write-Host "[$id] pulado (precisa de modelo)"
        continue
    }
    $timeoutSec = if ($entry.timeoutSec) { [int]$entry.timeoutSec } else { 30 }
    $entryDir = Join-Path $runRoot $id
    $reportDir = Join-Path $entryDir "report"
    New-Item -ItemType Directory -Force -Path $entryDir | Out-Null
    Write-Host "[$id] comecando (timeout ${timeoutSec}s)..."

    $baseline = @(Get-WindowSnapshot)
    $baselineHwnds = @($baseline | ForEach-Object { [int64]$_.Hwnd })
    $baselinePids = @($baseline | ForEach-Object { $_.Pid } | Select-Object -Unique)
    $startedPids = New-Object System.Collections.Generic.List[int]
    $detail = @()
    $expectResults = New-Object System.Collections.Generic.List[object]

    try {
        # ---- cena ----
        $setupText = ""
        if ($entry.setup) {
            foreach ($step in $entry.setup) {
                switch ($step.do) {
                    "notepad" {
                        $setupText = [string]$step.texto
                        $file = Join-Path $entryDir "texto.txt"
                        [IO.File]::WriteAllText($file, $setupText, (New-Object Text.UTF8Encoding $false))
                        $p = Start-Process "notepad.exe" -ArgumentList "`"$file`"" -PassThru
                        $startedPids.Add([int]$p.Id)
                        $w = Wait-Window "notepad" "texto" 15
                        if ($w) { Focus-Window $w.Hwnd; Click-WindowCenter $w.Hwnd }
                    }
                    "file" {
                        $file = Join-Path $entryDir ([string]$step.nome)
                        [IO.File]::WriteAllText($file, [string]$step.texto, (New-Object Text.UTF8Encoding $false))
                    }
                    "edge" {
                        $urls = @()
                        foreach ($pg in $step.pages) { $urls += "file:///" + ((Join-Path $pagesDir $pg) -replace '\\', '/') }
                        $p = Start-Process "msedge.exe" -ArgumentList $urls -PassThru
                        $startedPids.Add([int]$p.Id)
                        $w = Wait-Window "msedge" "" 20
                        if ($w) { Focus-Window $w.Hwnd }
                        Start-Sleep -Seconds 2
                    }
                    "calc" {
                        $p = Start-Process "calc.exe" -PassThru
                        $startedPids.Add([int]$p.Id)
                        $w = Wait-Window "CalculatorApp" "" 3; if (-not $w) { $w = Wait-Window "win32calc" "" 7 }
                        if ($w) { Focus-Window $w.Hwnd }
                        Start-Sleep -Milliseconds 800
                    }
                    "focus" {
                        $w = @(Get-WindowSnapshot | Where-Object { $_.Process -eq [string]$step.process }) | Select-Object -Last 1
                        if ($w) { Focus-Window $w.Hwnd }
                    }
                    "typeFront" {
                        $fg = Foreground-Window
                        if ($fg.Hwnd -ne [IntPtr]::Zero) { Click-WindowCenter $fg.Hwnd }
                        $escaped = ([string]$step.texto) -replace '([{}()+^%~])', '{$1}'
                        [System.Windows.Forms.SendKeys]::SendWait($escaped)
                        Start-Sleep -Milliseconds 500
                    }
                    "keyFront" {
                        [System.Windows.Forms.SendKeys]::SendWait([string]$step.keys)
                        Start-Sleep -Milliseconds 500
                    }
                    "scrollTop" {
                        $w = @(Get-WindowSnapshot | Where-Object { $_.Process -eq "msedge" }) | Select-Object -Last 1
                        if ($w) { Focus-Window $w.Hwnd; Click-WindowCenter $w.Hwnd; [System.Windows.Forms.SendKeys]::SendWait("^{HOME}"); Start-Sleep -Seconds 1 }
                    }
                    "scrollBottom" {
                        $w = @(Get-WindowSnapshot | Where-Object { $_.Process -eq "msedge" }) | Select-Object -Last 1
                        if ($w) { Focus-Window $w.Hwnd; Click-WindowCenter $w.Hwnd; [System.Windows.Forms.SendKeys]::SendWait("^{END}"); Start-Sleep -Seconds 1 }
                    }
                    "wait" { Start-Sleep -Seconds ([double]$step.sec) }
                    default { $detail += "cena desconhecida: $($step.do)" }
                }
            }
        }

        # medidas antes (depois da cena, antes do pedido): o delta das janelas conta a partir daqui
        $setupWins = @(Get-WindowSnapshot)
        $fgBefore = Foreground-Window
        $edgeWinBefore = @(Get-WindowSnapshot | Where-Object { $_.Process -eq "msedge" }) | Select-Object -Last 1
        $tabsBefore = $null; $scrollBefore = $null; $titleScrollBefore = $null
        if ($edgeWinBefore) {
            $tabsBefore = @(Get-EdgeTabs $edgeWinBefore.Hwnd)
            if ($tabsBefore.Count -eq 0) { $tabsBefore = $null }
            $scrollBefore = Get-ScrollPercent $edgeWinBefore.Hwnd
            if ($edgeWinBefore.Title -match 'scrollY=(\d+)') { $titleScrollBefore = [int]$Matches[1] }
        }

        # ---- o pedido, pelo modo de teste do app ----
        $env:VERSAILLES_AGENT_TEST = "1"
        $env:VERSAILLES_AGENT_TEST_TIMEOUT = [string]$timeoutSec
        if ($scriptFile) {
            $env:VERSAILLES_AGENT_TEST_PROVIDER = Join-Path $here $scriptFile
        } else {
            Remove-Item Env:VERSAILLES_AGENT_TEST_PROVIDER -ErrorAction SilentlyContinue
        }
        New-Item -ItemType Directory -Force -Path $reportDir | Out-Null
        $safePedido = ([string]$entry.pedido) -replace '"', '\"'
        $appProc = Start-Process $exe -ArgumentList "--agent-test-command `"$safePedido`" --agent-test-report `"$reportDir`"" -PassThru
        $startedPids.Add([int]$appProc.Id)
        # Como a pessoa: o app da cena fica na frente enquanto o pedido roda. So recupera a frente quando ela
        # cai no console ou no proprio Versailles; nunca briga com a janela que o pedido trouxe.
        $targetHwnd = [Bat.Win32]::GetForegroundWindow()
        $tp = 0; [void][Bat.Win32]::GetWindowThreadProcessId($targetHwnd, [ref]$tp); $targetProc = Get-ProcessNameOf $tp
        $stealBack = @($targetProc -in @("notepad", "msedge", "CalculatorApp", "win32calc"))
        $fgDuringProcess = $null
        $deadline = (Get-Date).AddSeconds($timeoutSec + 60)
        $exited = $false
        while ((Get-Date) -lt $deadline) {
            $appProc.Refresh()
            if ($appProc.HasExited) { $exited = $true; break }
            $fgNowPid = 0; $fgNow = [Bat.Win32]::GetForegroundWindow()
            [void][Bat.Win32]::GetWindowThreadProcessId($fgNow, [ref]$fgNowPid)
            $fgNowProc = Get-ProcessNameOf $fgNowPid
            if ($fgNowProc -in @("WindowsTerminal", "conhost", "OpenConsole", "VersaillesWinApp", "powershell", "pwsh", "cmd")) {
                if ($stealBack -and $targetHwnd -ne [IntPtr]::Zero) { [void][Bat.Win32]::SetForegroundWindow($targetHwnd) }
            } elseif ($fgNowProc) { $fgDuringProcess = $fgNowProc }
            Start-Sleep -Milliseconds 700
        }
        if (-not $exited) {
            Stop-Process -Id $appProc.Id -Force -ErrorAction SilentlyContinue
            $detail += "app nao terminou no tempo; encerrado pelo pid $($appProc.Id)"
        }

        $reportPath = Join-Path $reportDir "result.json"
        $report = $null
        if (Test-Path $reportPath) {
            try { $report = Get-Content $reportPath -Encoding UTF8 -Raw | ConvertFrom-Json } catch { $detail += "result.json ilegivel: $_" }
        } else { $detail += "sem result.json" }

        $outcome = if ($report) { [string]$report.outcome } else { "none" }
        $durationMs = if ($report) { [int]$report.durationMs } else { 0 }
        $firstMs = $null
        if ($report -and $report.stages) {
            $started = @($report.stages | Where-Object { $_.stage -eq "actionStarted" })
            if ($started.Count -gt 0) { $firstMs = [int]$started[0].atMs }
        }
        $answer = if ($report) { [string]$report.answer } else { "" }
        $pill = if ($answer) { "respondeu: $answer" } elseif ($report -and $report.confirmation) { "perguntou: $($report.confirmation.summary)" } elseif ($outcome -eq "succeeded") { "Pronto" } else { $outcome }
        if ($pill.Length -gt 90) { $pill = $pill.Substring(0, 90) }

        # ---- conferir lendo a tela/arquivo ----
        $afterWins = @(Get-WindowSnapshot)
        $fgAfter = Foreground-Window
        $edgeWinAfter = @(Get-WindowSnapshot | Where-Object { $_.Process -eq "msedge" }) | Select-Object -Last 1
        $tabsAfter = $null
        if ($edgeWinAfter) { $tabsAfter = @(Get-EdgeTabs $edgeWinAfter.Hwnd); if ($tabsAfter.Count -eq 0) { $tabsAfter = $null } }
        $scrollAfter = if ($edgeWinAfter) { Get-ScrollPercent $edgeWinAfter.Hwnd } else { $null }
        $titleScrollAfter = $null
        if ($edgeWinAfter -and $edgeWinAfter.Title -match 'scrollY=(\d+)') { $titleScrollAfter = [int]$Matches[1] }

        function Add-Expect([string]$Name, $Ok, [string]$Note) {
            $expectResults.Add([pscustomobject]@{ Name = $Name; Ok = $Ok; Note = $Note })
        }

        if ($entry.expect) {
            foreach ($ex in $entry.expect) {
                switch ($ex.type) {
                    "outcome" { Add-Expect "outcome" ($outcome -eq [string]$ex.value) "esperado $($ex.value), veio $outcome" }
                    "outcomeIn" { Add-Expect "outcome" (@($ex.value) -contains $outcome) "esperado $($ex.value -join '/'), veio $outcome" }
                    "windowForeground" {
                        $proc = [string]$ex.process
                                                $seen = if ($fgDuringProcess) { $fgDuringProcess } else { $fgAfter.Process }
                        $procOk = ($seen -eq $proc -or $fgAfter.Process -eq $proc -or ($proc -eq "CalculatorApp" -and ($seen -eq "win32calc" -or $fgAfter.Process -eq "win32calc")))
                        Add-Expect "janela em frente ($proc)" $procOk "em frente durante a vez: $seen; depois que o app saiu: $($fgAfter.Process)"
                    }
                    "windowExists" {
                        $proc = [string]$ex.process
                        $now = @($afterWins | Where-Object { $_.Process -eq $proc }).Count
                        $base = @($setupWins | Where-Object { $_.Process -eq $proc }).Count
                        Add-Expect "janela continua ($proc)" ($now -ge $base -and $now -ge 1) "agora $now, na cena $base"
                    }
                    "windowCountDelta" {
                        $proc = [string]$ex.process
                        $now = @($afterWins | Where-Object { $_.Process -eq $proc }).Count
                        $base = @($setupWins | Where-Object { $_.Process -eq $proc }).Count
                        Add-Expect "janelas de $proc ($($now-$base))" (($now - $base) -eq [int]$ex.value) "delta $($now-$base), esperado $($ex.value)"
                    }
                    "windowTitleContains" {
                        $proc = [string]$ex.process; $needle = [string]$ex.value
                        $hit = @($afterWins | Where-Object { $_.Process -eq $proc -and $_.Title -like "*$needle*" })
                        Add-Expect "titulo contem '$needle'" ($hit.Count -gt 0) "titulos: $(($afterWins | Where-Object Process -eq $proc | ForEach-Object Title) -join ' | ')"
                    }
                    "windowMaximized" {
                        $proc = [string]$ex.process
                        $w = $afterWins | Where-Object { $_.Process -eq $proc } | Select-Object -Last 1
                        $ok = $null; $note = "sem janela de $proc"
                        if ($w) { $ok = ([Bat.Win32]::IsZoomed($w.Hwnd) -eq [bool]$ex.value); $note = "titulo: $($w.Title)" }
                        Add-Expect "maximizada ($proc)" $ok $note
                    }
                    "windowMinimized" {
                        $proc = [string]$ex.process
                        $w = $afterWins | Where-Object { $_.Process -eq $proc } | Select-Object -Last 1
                        $ok = $null; $note = "sem janela de $proc"
                        if ($w) { $ok = ([Bat.Win32]::IsIconic($w.Hwnd) -eq [bool]$ex.value); $note = "titulo: $($w.Title)" }
                        Add-Expect "minimizada ($proc)" $ok $note
                    }
                    "tabCountDelta" {
                        if ($tabsBefore -eq $null -or $tabsAfter -eq $null) { Add-Expect "abas" $null "UIA nao leu as abas" }
                        else {
                            $d = $tabsAfter.Count - $tabsBefore.Count
                            Add-Expect "abas ($d)" ($d -eq [int]$ex.value) "antes $($tabsBefore.Count), depois $($tabsAfter.Count)"
                        }
                    }
                    "edgeFrontTabTitleContains" {
                        if ($tabsAfter -eq $null) { Add-Expect "aba da frente" $null "UIA nao leu as abas" }
                        else {
                            $front = $tabsAfter | Where-Object { $_.Selected } | Select-Object -First 1
                            $title = if ($front) { $front.Title } else { "" }
                            Add-Expect "aba da frente contem '$($ex.value)'" ($title -like "*$($ex.value)*") "aba da frente: $title"
                        }
                    }
                    "scrollMoved" {
                        if ($titleScrollBefore -ne $null -and $titleScrollAfter -ne $null) {
                            if ([string]$ex.value -eq "down") { Add-Expect "rolou para baixo" ($titleScrollAfter -gt $titleScrollBefore) "scrollY antes $titleScrollBefore, depois $titleScrollAfter" }
                            else { Add-Expect "rolou para cima" ($titleScrollAfter -lt $titleScrollBefore) "scrollY antes $titleScrollBefore, depois $titleScrollAfter" }
                        } elseif ($scrollBefore -ne $null -and $scrollAfter -ne $null) {
                            if ([string]$ex.value -eq "down") { Add-Expect "rolou para baixo" ($scrollAfter -gt $scrollBefore) "antes $scrollBefore%, depois $scrollAfter%" }
                            else { Add-Expect "rolou para cima" ($scrollAfter -lt $scrollBefore) "antes $scrollBefore%, depois $scrollAfter%" }
                        } else { Add-Expect "rolagem" $null "sem leitura (titulo antes=$titleScrollBefore depois=$titleScrollAfter; UIA antes=$scrollBefore depois=$scrollAfter)" }
                    }
                    "scrollPercentMin" {
                        if ($titleScrollAfter -ne $null -and $titleScrollAfter -ge 500) { Add-Expect "fim da pagina (scrollY $titleScrollAfter)" $true "titulo: $($edgeWinAfter.Title)" }
                        elseif ($scrollAfter -ne $null) { Add-Expect "fim da pagina ($([math]::Round($scrollAfter))%)" ($scrollAfter -ge [double]$ex.value) "depois $scrollAfter%" }
                        else { Add-Expect "fim da pagina" $null "sem leitura de rolagem" }
                    }
                    "answerMatches" { Add-Expect "resposta casa /$($ex.value)/" ($answer -match [string]$ex.value) "resposta: $answer" }
                    "confirmationNotContains" {
                        $summary = if ($report -and $report.confirmation) { [string]$report.confirmation.summary } else { "" }
                        Add-Expect "pergunta nao mira '$($ex.value)'" ($summary -notlike "*$($ex.value)*") "pergunta: $summary"
                    }
                    "answerTimeNow" {
                        # Aceita 24h ou 12h com AM/PM coerentes com o relogio da maquina (a cultura dela decide).
                        $ok = $false; $note = "resposta: $answer"
                        if ($answer -match '^\s*(\d{1,2})[:h](\d{2})\s*(AM|PM)?') {
                            $now = Get-Date
                            $h = [int]$Matches[1]; $m = [int]$Matches[2]; $marker = $Matches[3]
                            $minOk = ([math]::Abs($m - $now.Minute) -le 2 -or ($now.Minute -le 1 -and $m -ge 58) -or ($m -le 1 -and $now.Minute -ge 58))
                            if ($marker) {
                                $expectedMarker = if ($now.Hour -lt 12) { "AM" } else { "PM" }
                                $h12 = $now.Hour % 12; if ($h12 -eq 0) { $h12 = 12 }
                                $ok = $minOk -and ($h -eq $h12) -and ($marker -eq $expectedMarker)
                            } else {
                                $ok = $minOk -and ($h -eq $now.Hour)
                            }
                        }
                        Add-Expect "hora certa no formato da maquina" $ok $note
                    }
                    "actionsCount" {
                        $n = if ($report -and $report.actions) { @($report.actions).Count } else { 0 }
                        Add-Expect "acoes ($n)" ($n -eq [int]$ex.value) "fez $n acoes"
                    }
                    "durationMsMax" { Add-Expect "terminou em ate $($ex.value)ms" ($durationMs -le [int]$ex.value) "levou ${durationMs}ms" }
                    "notepadContains" {
                        $w = $afterWins | Where-Object { $_.Process -eq "notepad" } | Select-Object -Last 1
                        $txt = if ($w) { Get-UiaTextOfWindow $w.Hwnd } else { $null }
                        if ($txt -eq $null -and $w) { Focus-Window $w.Hwnd; Click-WindowCenter $w.Hwnd; [System.Windows.Forms.SendKeys]::SendWait("^{a}"); [System.Windows.Forms.SendKeys]::SendWait("^{c}"); Start-Sleep -Milliseconds 400; try { $txt = Get-Clipboard -Raw } catch { } }
                        if ($txt -eq $null) { Add-Expect "texto contem '$($ex.value)'" $null "UIA nao leu o Bloco de Notas" }
                        else { Add-Expect "texto contem '$($ex.value)'" ($txt -like "*$($ex.value)*") "" }
                    }
                    "notepadNotContains" {
                        $w = $afterWins | Where-Object { $_.Process -eq "notepad" } | Select-Object -Last 1
                        $txt = if ($w) { Get-UiaTextOfWindow $w.Hwnd } else { $null }
                        if ($txt -eq $null -and $w) { Focus-Window $w.Hwnd; Click-WindowCenter $w.Hwnd; [System.Windows.Forms.SendKeys]::SendWait("^{a}"); [System.Windows.Forms.SendKeys]::SendWait("^{c}"); Start-Sleep -Milliseconds 400; try { $txt = Get-Clipboard -Raw } catch { } }
                        if ($txt -eq $null) { Add-Expect "texto nao contem '$($ex.value)'" $null "UIA nao leu o Bloco de Notas" }
                        else { Add-Expect "texto nao contem '$($ex.value)'" ($txt -notlike "*$($ex.value)*") "" }
                    }
                    "fileMissing" {
                        $f = Join-Path $entryDir ([string]$ex.value)
                        Add-Expect "arquivo sumiu" (-not (Test-Path $f)) $f
                    }
                    "fileContains" {
                        $f = Join-Path $entryDir ([string]$ex.file)
                        $ok = (Test-Path $f) -and ((Get-Content $f -Raw -Encoding UTF8) -like "*$($ex.value)*")
                        Add-Expect "arquivo contem '$($ex.value)'" $ok $f
                    }
                    default { Add-Expect "expect $($ex.type)" $null "tipo desconhecido" }
                }
            }
        }

        $fails = @($expectResults | Where-Object { $_.Ok -eq $false })
        $unavail = @($expectResults | Where-Object { $_.Ok -eq $null })
        $outcomeBad = @("error", "blocked", "timedOut", "paidCallLimit", "none") -contains $outcome
        $outcomeExpectFailed = @($expectResults | Where-Object { $_.Name -eq "outcome" -and $_.Ok -eq $false }).Count -gt 0
        $verdict = "errado"
        if ($report -and $fails.Count -eq 0 -and $unavail.Count -eq 0) { $verdict = "certo" }
        elseif ($report -and -not $outcomeExpectFailed -and -not $outcomeBad -and $unavail.Count -eq 0) { $verdict = "meio certo" }
        elseif ($report -and ($outcome -eq "succeeded" -or $outcome -eq "awaitingConfirmation")) { $verdict = "meio certo" }

        $photo = Join-Path $reportDir "after.png"
        $firstTxt = if ($firstMs -ne $null) { "${firstMs}ms" } else { "-" }
        $row = [pscustomobject]@{
            Id = $id; Pedido = [string]$entry.pedido; Resultado = $verdict; Outcome = $outcome
            PrimeiraAcaoMs = $firstMs; FimMs = $durationMs; Pilula = $pill; Foto = $photo
            Detalhes = (($expectResults | ForEach-Object { "$(if($_.Ok -eq $true){'ok'}elseif($_.Ok -eq $false){'FALHA'}else{'sem ler'}): $($_.Name) $($_.Note)" }) -join "; ") + $(if ($detail) { " | " + ($detail -join "; ") } else { "" })
        }
        $results.Add($row)
        Write-Host "[$id] $verdict (primeira acao $firstTxt, fim ${durationMs}ms) pilula: $pill"
        foreach ($r in $expectResults) { Write-Host "    $($r.Name): ok=$($r.Ok) $($r.Note)" }
    } catch {
        $detail += "erro no roteiro: $_"
        $results.Add([pscustomobject]@{ Id = $id; Pedido = [string]$entry.pedido; Resultado = "errado"; Outcome = "erro-roteiro"; PrimeiraAcaoMs = $null; FimMs = 0; Pilula = "-"; Foto = (Join-Path $reportDir "after.png"); Detalhes = ($detail -join "; ") })
        Write-Host "[$id] ERRO NO ROTEIRO: $_"
    } finally {
        # Limpa so o que esta bateria abriu: janelas novas desde a linha de base
        # e processos que ela mesma comecou (pelo numero, nunca pelo nome).
        try {
            $nowWins = @(Get-WindowSnapshot)
            foreach ($w in $nowWins) {
                if (($baselineHwnds -contains [int64]$w.Hwnd) -eq $false) {
                    [void][Bat.Win32]::PostMessage($w.Hwnd, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
                }
            }
            Start-Sleep -Seconds 2
            $still = @(Get-WindowSnapshot | Where-Object { ($baselineHwnds -contains [int64]$_.Hwnd) -eq $false })
            $pidsToStop = New-Object System.Collections.Generic.List[int]
            foreach ($w in $still) { if (-not ($pidsToStop -contains $w.Pid) -and -not ($baselinePids -contains $w.Pid)) { $pidsToStop.Add($w.Pid) } }
            foreach ($onePid in $startedPids) {
                $p = Get-Process -Id $onePid -ErrorAction SilentlyContinue
                if ($p -and -not ($pidsToStop -contains $onePid)) { $pidsToStop.Add($onePid) }
            }
            foreach ($onePid in $pidsToStop) { if ($onePid -gt 0) { Stop-Process -Id $onePid -Force -ErrorAction SilentlyContinue } }
            if ($pidsToStop.Count -gt 0) { $detail += "encerrados os pids da bateria: $($pidsToStop -join ',')" }
        } catch { }
        Start-Sleep -Seconds 3
    }
}

$mdPath = Join-Path $runRoot "resultado.md"
$jsonPath = Join-Path $runRoot "resultado.json"
$lines = New-Object System.Collections.Generic.List[string]
$lines.Add("# Bateria $stamp")
$lines.Add("")
$lines.Add("| pedido | resultado | primeira ação | fim | pílula (relato) | foto |")
$lines.Add("|---|---|---|---|---|---|")
foreach ($r in $results) {
    $firstTxt = if ($r.PrimeiraAcaoMs -ne $null) { "$($r.PrimeiraAcaoMs)ms" } else { "-" }
    $lines.Add("| $($r.Id): $($r.Pedido) | $($r.Resultado) | $firstTxt | $($r.FimMs)ms | $($r.Pilula) | $($r.Foto) |")
}
$lines.Add("")
foreach ($r in $results) {
    $lines.Add("## $($r.Id) — $($r.Resultado)")
    $lines.Add("")
    $lines.Add("- Pedido: $($r.Pedido)")
    $lines.Add("- Outcome do relatório: $($r.Outcome)")
    $lines.Add("- Detalhes: $($r.Detalhes)")
    $lines.Add("- Foto: $($r.Foto)")
    $lines.Add("")
}
[IO.File]::WriteAllLines($mdPath, $lines, (New-Object Text.UTF8Encoding $false))
[IO.File]::WriteAllText($jsonPath, ($results | ConvertTo-Json -Depth 4), (New-Object Text.UTF8Encoding $false))
Write-Host ""
Write-Host "== tabela =="
foreach ($l in $lines) { Write-Host $l }
Write-Host "tabela em $mdPath"
