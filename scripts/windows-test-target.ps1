# Disposable isolated test target for versailles-win manual checks.
# Run: powershell -STA -File scripts\windows-test-target.ps1
# Two boxes: "testbox" (plain) and "passwordbox" (system password char).
Add-Type -AssemblyName System.Windows.Forms
$form = New-Object System.Windows.Forms.Form
$form.Text = "versailles-uia-test (pid $PID)"
$form.Width = 640
$form.Height = 260
$tb = New-Object System.Windows.Forms.TextBox
$tb.Multiline = $true
$tb.AccessibleName = "testbox"
$tb.Dock = 'Top'
$tb.Height = 80
$form.Controls.Add($tb)
$pw = New-Object System.Windows.Forms.TextBox
$pw.UseSystemPasswordChar = $true
$pw.AccessibleName = "passwordbox"
$pw.Dock = 'Top'
$pw.Height = 80
$form.Controls.Add($pw)
[void]$form.ShowDialog()
