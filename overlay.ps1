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
[void]$menu.Items.Add('Settings', $null, { Start-Process notepad $Cfg })
[void]$menu.Items.Add('Quit', $null, { $f.Close() })
$tray.ContextMenuStrip = $menu

$t = New-Object Windows.Forms.Timer
$t.Interval = 1000
$t.Add_Tick({
    if ($script:node.HasExited) { $script:node = Start-Check }
    if (Test-Path $Status) {
        $new = (Get-Item $Status).LastWriteTime
        if ($new -ne $script:last) { $script:last = $new; $l.Text = Get-Content $Status -Raw -Encoding UTF8 }
    }
    $processId = 0
    [void][Win]::GetWindowThreadProcessId([Win]::GetForegroundWindow(), [ref]$processId)
    $game = (Get-Process -Id $processId -ErrorAction SilentlyContinue).ProcessName -like 'FactoryGame*'
    $f.Opacity = if ($game) { 0.75 } else { 0 }   # Opacity instead of Hide/Show: never steals focus from the game
    if ($game) {
        $screen = [Windows.Forms.Screen]::PrimaryScreen.Bounds
        $f.Location = New-Object Drawing.Point(($screen.Right - $f.Width - 20), 160)   # below the objective panel
        [void][Win]::SetWindowPos($f.Handle, [IntPtr](-1), 0, 0, 0, 0, 0x13)   # back on top, without focus
    }
})
$t.Start()
$f.Add_FormClosed({ $t.Stop(); $tray.Dispose(); Stop-Process -Id $script:node.Id -Force -ErrorAction SilentlyContinue })
[Windows.Forms.Application]::Run($f)
