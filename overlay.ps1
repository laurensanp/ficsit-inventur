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
  [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int vk);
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
$f.BackgroundImageLayout = 'None'

# Drawn as one picture: an icon and a line per item, missing in orange, too much in blue
$Json   = Join-Path $Dir 'status.json'
$Icons  = Join-Path $Dir 'icons'
$font   = New-Object Drawing.Font('Consolas', 9)
$small  = New-Object Drawing.Font('Consolas', 8)
$colors = @{
    missing = New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(250, 149, 73))
    surplus = New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(110, 190, 255))
    title   = New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(190, 190, 190))
}
$script:images = @{}
function Get-Icon($cls) {
    if (-not $script:images.ContainsKey($cls)) {
        $file = Join-Path $Icons "$cls.png"
        if (-not (Test-Path $file)) { return $null }   # not downloaded yet: try again next time
        # from bytes, so the file is not locked
        $script:images[$cls] = [Drawing.Image]::FromStream((New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($file))))
    }
    $script:images[$cls]
}
function Show-Status {
    $data = if (Test-Path $Json) { Get-Content $Json -Raw -Encoding UTF8 | ConvertFrom-Json } else { $null }
    $title = if ($data) { $data.title } else { 'Ficsit-Inventur: loading inventory ...' }
    $rows = @(if ($data) { $data.rows })
    $measure = [Drawing.Graphics]::FromImage((New-Object Drawing.Bitmap 1, 1))
    $rowH = 18; $pad = 6; $icon = 16
    $nameW = 0; foreach ($r in $rows) { $nameW = [Math]::Max($nameW, $measure.MeasureString($r.name, $font).Width) }
    $numW = $measure.MeasureString('+00000 ', $font).Width
    $w = [int][Math]::Max($measure.MeasureString($title, $small).Width + 2 * $pad, 3 * $pad + $icon + $nameW + $numW)
    $measure.Dispose()
    $h = [int](2 * $pad + 22 + $rows.Count * $rowH + $(if ($data.more) { $rowH } else { 0 }) + $(if ($data.moreSurplus) { $rowH } else { 0 }))
    $bmp = New-Object Drawing.Bitmap $w, $h
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.TextRenderingHint = 'ClearTypeGridFit'; $g.InterpolationMode = 'HighQualityBicubic'; $g.Clear([Drawing.Color]::Black)
    $g.DrawString($title, $small, $colors.title, $pad, $pad)
    $y = $pad + 16
    $prev = 'missing'
    foreach ($r in $rows) {
        if ($r.kind -ne $prev) {   # end of the missing part: its "... more", then a gap
            if ($data.more) { $g.DrawString("... and $($data.more) more", $small, $colors.title, $pad + $icon + $pad, $y + 2); $y += $rowH; $data.more = 0 }
            $y += 6; $prev = $r.kind
        }
        $img = Get-Icon $r.cls
        if ($img) { $g.DrawImage($img, $pad, $y + 1, $icon, $icon) }
        $brush = $colors[[string]$r.kind]
        $g.DrawString($r.name, $font, $brush, $pad + $icon + $pad, $y + 2)
        $num = $(if ($r.kind -eq 'surplus') { '+' } else { '' }) + $r.n
        $g.DrawString($num.PadLeft(6), $font, $brush, $pad + $icon + $pad + $nameW, $y + 2)   # right-aligned in a fixed font
        $y += $rowH
    }
    if ($data.more) { $g.DrawString("... and $($data.more) more", $small, $colors.title, $pad + $icon + $pad, $y + 2); $y += $rowH }
    if ($data.moreSurplus) { $g.DrawString("... and $($data.moreSurplus) more", $small, $colors.surplus, $pad + $icon + $pad, $y + 2) }
    $g.Dispose()
    $old = $f.BackgroundImage
    $f.ClientSize = New-Object Drawing.Size($w, $h)
    $f.BackgroundImage = $bmp
    if ($old) { $old.Dispose() }
    $script:placed = $false
}
Show-Status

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

# Show/hide key, "toggleKey" in settings.json: a key name like Insert, F8 or Home (default Insert).
# Read only while the game is in front and never taken from the game, so the game still gets the key too.
function Get-ToggleKey {
    $name = try { (Get-Content $Cfg -Raw -Encoding UTF8 | ConvertFrom-Json).toggleKey } catch { $null }
    $key = try { [Enum]::Parse([Windows.Forms.Keys], [string]$name, $true) } catch { [Windows.Forms.Keys]::Insert }   # any case; unknown name: Insert
    if (-not $name) { $key = [Windows.Forms.Keys]::Insert }
    [int]$key
}
$script:toggle = Get-ToggleKey; $script:cfgTime = $null
$script:shown = $true; $script:keyDown = $false

# Status file and checker: once a second is enough
$t = New-Object Windows.Forms.Timer
$t.Interval = 1000
$t.Add_Tick({
    if ($script:node.HasExited) { $script:node = Start-Check }
    $c = (Get-Item $Cfg -ErrorAction SilentlyContinue).LastWriteTime
    if ($c -ne $script:cfgTime) { $script:cfgTime = $c; $script:toggle = Get-ToggleKey }
    if (Test-Path $Json) {
        $new = (Get-Item $Json).LastWriteTime
        if ($new -ne $script:last) { $script:last = $new; Show-Status }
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
        $script:keyDown = $true   # a key still held from before the switch does not count
    }
    if ($script:game) {
        $down = ([Win]::GetAsyncKeyState($script:toggle) -band 0x8000) -ne 0
        if ($down -and -not $script:keyDown) { $script:shown = -not $script:shown }
        $script:keyDown = $down
    }
    $o = if ($script:game -and $script:shown) { 0.75 } else { 0 }   # Opacity instead of Hide/Show: never steals focus from the game
    if ([Math]::Abs($f.Opacity - $o) -gt 0.01) { $f.Opacity = $o }   # Opacity is stored in 1/255 steps
    if ($script:game -and $script:shown) {
        $screen = [Windows.Forms.Screen]::PrimaryScreen.Bounds
        $x = $screen.Right - $f.Width - 20; $y = $screen.Top + [int](($screen.Height - $f.Height) / 2)   # right edge, middle of the screen
        if ($f.Left -ne $x -or $f.Top -ne $y) { $f.Location = New-Object Drawing.Point($x, $y) }
        [void][Win]::SetWindowPos($f.Handle, [IntPtr](-1), 0, 0, 0, 0, 0x13)   # back on top, without focus
    }
})
$v.Start()
$f.Add_FormClosed({ $t.Stop(); $v.Stop(); $tray.Dispose(); Stop-Process -Id $script:node.Id -Force -ErrorAction SilentlyContinue })
[Windows.Forms.Application]::Run($f)
