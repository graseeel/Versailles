# Run once on a dedicated desktop with Swift 6.4.4, VS 2022 and Developer Mode
# (three runtime tests create symbolic links). Copy these scripts to C:\ci
# outside the disposable checkout. Reinstall from a reviewed revision only.
# Reserve http://+:18742/ for dev, then publish that port privately. Set
# WINDOWS_CI_URL and WINDOWS_CI_TOKEN as secrets and WINDOWS_INSTABOX to true.
# The checkout is never used for packaging or signing.
$ErrorActionPreference = 'Stop'
$task = 'VersaillesCIDesktop'
$args = '-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File C:\ci\serve.ps1'
$a = New-ScheduledTaskAction -Execute powershell.exe -Argument $args
$p = New-ScheduledTaskPrincipal -UserId dev -LogonType Interactive -RunLevel Limited
$t = New-ScheduledTaskTrigger -AtLogOn -User dev
$s = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
Register-ScheduledTask -TaskName $task -Action $a -Principal $p -Trigger $t -Settings $s -Force | Select-Object State
Start-ScheduledTask -TaskName $task
Start-Sleep 3
(Get-ScheduledTask $task).State
(Get-ScheduledTaskInfo $task).LastTaskResult
