# Ficsit-Inventur overlay: small window at the top right over Satisfactory, clicks pass through.
# Visible only while the game is in the foreground. The game must run in "Borderless Window" mode,
# real fullscreen allows no windows on top.
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type @'
using System; using System.Runtime.InteropServices;
public static class Win {
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr h, int i);
  [DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr h, int i, int v);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int w, int hgt, uint f);
}
'@
$Dir    = $PSScriptRoot
$Status = Join-Path $Dir 'status.txt'
$Cfg    = Join-Path $Dir 'settings.json'

function Start-Check {
    Start-Process node "`"$Dir\inventur.mjs`" --watch" -WorkingDirectory $Dir -WindowStyle Hidden -PassThru
}
$script:node = Start-Check
$script:last = $null

$f = New-Object Windows.Forms.Form
$f.FormBorderStyle = 'None'; $f.ShowInTaskbar = $false; $f.TopMost = $true
$f.BackColor = 'Black'; $f.Opacity = 0; $f.StartPosition = 'Manual'
$f.AutoSize = $true; $f.AutoSizeMode = 'GrowAndShrink'
$l = New-Object Windows.Forms.Label
$l.AutoSize = $true; $l.ForeColor = [Drawing.Color]::FromArgb(250, 149, 73); $l.Padding = 8
$l.Font = New-Object Drawing.Font('Consolas', 11)
$l.Text = 'Ficsit-Inventur: loading inventory ...'
$f.Controls.Add($l)
# Clicks pass through the window (WS_EX_TRANSPARENT), not in Alt+Tab (WS_EX_TOOLWINDOW)
$f.Add_Shown({ [void][Win]::SetWindowLong($f.Handle, -20, ([Win]::GetWindowLong($f.Handle, -20) -bor 0x800A0)) })

$tray = New-Object Windows.Forms.NotifyIcon
$tray.Icon = [Drawing.SystemIcons]::Information; $tray.Text = 'Ficsit-Inventur'; $tray.Visible = $true
$menu = New-Object Windows.Forms.ContextMenuStrip
# Preset entries: built in plus your own from settings.json, the current one ticked. A click writes "preset", the checker picks it up
$menu.Add_Opening({
    $menu.Items.Clear()
    $s = Get-Content $Cfg -Raw -Encoding UTF8 | ConvertFrom-Json
    $current = if ($s.preset) { $s.preset } else { 'build' }
    $names = @('build', 'milestones', 'explore', 'all') + @($s.presets.PSObject.Properties.Name | Where-Object { $_ })
    foreach ($n in $names) {
        $item = $menu.Items.Add("Preset: $n", $null, {
            param($sender)
            $s = Get-Content $Cfg -Raw -Encoding UTF8 | ConvertFrom-Json
            $s | Add-Member preset ($sender.Tag) -Force
            [IO.File]::WriteAllText($Cfg, ($s | ConvertTo-Json -Depth 10))   # UTF-8 without BOM
        })
        $item.Tag = $n; $item.Checked = ($n -eq $current)
    }
    [void]$menu.Items.Add('-')
    [void]$menu.Items.Add('Settings', $null, { Start-Process notepad $Cfg })
    [void]$menu.Items.Add('Quit', $null, { $f.Close() })
    $_.Cancel = $false
})
[void]$menu.Items.Add('...')   # an empty menu would not open
$tray.ContextMenuStrip = $menu

# Status file and checker: once a second is enough
$t = New-Object Windows.Forms.Timer
$t.Interval = 1000
$t.Add_Tick({
    if ($script:node.HasExited) { $script:node = Start-Check }
    if (Test-Path $Status) {
        $new = (Get-Item $Status).LastWriteTime
        if ($new -ne $script:last) { $script:last = $new; $l.Text = Get-Content $Status -Raw -Encoding UTF8 }
    }
})
$t.Start()

# Game in front? Checked every 50 ms, so the overlay is gone the moment you leave the game.
# The process is only looked up when the foreground window changes.
$script:fg = [IntPtr]::Zero; $script:game = $false
$v = New-Object Windows.Forms.Timer
$v.Interval = 50
$v.Add_Tick({
    $h = [Win]::GetForegroundWindow()
    if ($h -ne $script:fg) {
        $script:fg = $h
        $processId = 0
        [void][Win]::GetWindowThreadProcessId($h, [ref]$processId)
        $script:game = (Get-Process -Id $processId -ErrorAction SilentlyContinue).ProcessName -like 'FactoryGame*'
        $f.Opacity = if ($script:game) { 0.75 } else { 0 }   # Opacity instead of Hide/Show: never steals focus from the game
    }
    if ($script:game) {
        $screen = [Windows.Forms.Screen]::PrimaryScreen.Bounds
        $x = $screen.Right - $f.Width - 20
        if ($f.Left -ne $x -or $f.Top -ne 160) { $f.Location = New-Object Drawing.Point($x, 160) }   # below the objective panel
        [void][Win]::SetWindowPos($f.Handle, [IntPtr](-1), 0, 0, 0, 0, 0x13)   # back on top, without focus
    }
})
$v.Start()
$f.Add_FormClosed({ $t.Stop(); $v.Stop(); $tray.Dispose(); Stop-Process -Id $script:node.Id -Force -ErrorAction SilentlyContinue })
[Windows.Forms.Application]::Run($f)
