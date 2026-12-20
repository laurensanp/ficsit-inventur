# Ficsit-Inventur overlay: small panel at the right edge over Satisfactory, clicks pass through.
# Visible only while the game is in the foreground. The game must run in "Borderless Window" mode,
# real fullscreen allows no windows on top.
param([string]$Preview)   # -Preview out.png: draw status.json once into a picture and quit
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class Win {
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr h, int i);
  [DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr h, int i, int v);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int w, int hgt, uint f);
  [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int vk);
  [DllImport("user32.dll")] static extern IntPtr GetDC(IntPtr h);
  [DllImport("user32.dll")] static extern int ReleaseDC(IntPtr h, IntPtr dc);
  [DllImport("gdi32.dll")] static extern IntPtr CreateCompatibleDC(IntPtr dc);
  [DllImport("gdi32.dll")] static extern bool DeleteDC(IntPtr dc);
  [DllImport("gdi32.dll")] static extern IntPtr SelectObject(IntPtr dc, IntPtr o);
  [DllImport("gdi32.dll")] static extern bool DeleteObject(IntPtr o);
  [StructLayout(LayoutKind.Sequential)] struct PT { public int x, y; }
  [StructLayout(LayoutKind.Sequential)] struct SZ { public int cx, cy; }
  [StructLayout(LayoutKind.Sequential, Pack = 1)] struct BF { public byte op, flags, alpha, format; }
  [DllImport("user32.dll")] static extern bool UpdateLayeredWindow(IntPtr h, IntPtr dst, ref PT pos, ref SZ size, IntPtr src, ref PT srcPos, int key, ref BF blend, int flags);
  // The picture with its own transparency per pixel (see-through panel, solid text), at x/y, faded as a whole by alpha
  public static bool Push(IntPtr h, System.Drawing.Bitmap bmp, int x, int y, byte alpha) {
    IntPtr screen = GetDC(IntPtr.Zero), mem = CreateCompatibleDC(screen);
    IntPtr hb = bmp.GetHbitmap(System.Drawing.Color.FromArgb(0)), old = SelectObject(mem, hb);
    PT pos = new PT { x = x, y = y }, src = new PT(); SZ size = new SZ { cx = bmp.Width, cy = bmp.Height };
    BF bf = new BF { op = 0, flags = 0, alpha = alpha, format = 1 };
    bool ok = UpdateLayeredWindow(h, screen, ref pos, ref size, mem, ref src, 0, ref bf, 2);
    SelectObject(mem, old); DeleteObject(hb); DeleteDC(mem); ReleaseDC(IntPtr.Zero, screen);
    return ok;
  }
}
'@ -ReferencedAssemblies System.Drawing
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
$f.StartPosition = 'Manual'; $f.Location = New-Object Drawing.Point(-32000, -32000); $f.Size = New-Object Drawing.Size(1, 1)   # off screen until the first picture

# Drawn like the game's own hologram labels: a see-through grey panel, white title, orange line,
# tilted in perspective (left edge taller than the right). Missing counts orange, too much blue.
$Json   = Join-Path $Dir 'status.json'
$Icons  = Join-Path $Dir 'icons'
$fonts  = @{
    title = New-Object Drawing.Font('Segoe UI', 11, [Drawing.FontStyle]::Bold)
    row   = New-Object Drawing.Font('Segoe UI', 9.5)
    info  = New-Object Drawing.Font('Segoe UI', 8)
}
$white  = New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(245, 245, 245))
$grey   = New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(185, 185, 185))
$orange = [Drawing.Color]::FromArgb(240, 140, 45)
$colors = @{
    missing = New-Object Drawing.SolidBrush $orange
    surplus = New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(110, 190, 255))
}
$panel  = New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(150, 32, 32, 34))
$line   = New-Object Drawing.Pen $orange, 2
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
# Flat panel first, then tilted: column by column, each one shorter towards the right
function New-Panel($data) {
    $rows = @(if ($data) { $data.rows })
    $info = if ($data -and $data.title -match 'as of ([^,]+), ([^,]+), tier (\d+)') { "$($Matches[2])  $([char]0xB7)  tier $($Matches[3])  $([char]0xB7)  $($Matches[1])" } elseif ($data) { $data.title } else { 'loading inventory ...' }
    $rowH = 24; $pad = 10; $ringD = 18; $icon = 18   # ringD: the room for the icon
    $measure = [Drawing.Graphics]::FromImage((New-Object Drawing.Bitmap 1, 1))
    $exact = [Drawing.StringFormat]::GenericTypographic   # measures the text itself, no padding around it
    $nameW = 0; foreach ($r in $rows) { $nameW = [Math]::Max($nameW, $measure.MeasureString("$($r.name): +$($r.n)", $fonts.row, 999, $exact).Width) }
    $numW = 24   # the gap after the colon and room at the right edge
    $w = [int][Math]::Max([Math]::Max($measure.MeasureString('Inventory', $fonts.title).Width, $measure.MeasureString($info, $fonts.info).Width) + 2 * $pad, 2 * $pad + $ringD + 8 + $nameW + $numW + 6)
    $measure.Dispose()
    $extra = $(if ($data.more) { 1 } else { 0 }) + $(if ($data.moreSurplus) { 1 } else { 0 })
    $h = [int](46 + $rows.Count * $rowH + $extra * 18 + $(if ($rows | Where-Object kind -eq 'surplus') { 6 } else { 0 }) + $pad)
    $flat = New-Object Drawing.Bitmap $w, $h, ([Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [Drawing.Graphics]::FromImage($flat)
    $g.TextRenderingHint = 'AntiAliasGridFit'; $g.SmoothingMode = 'AntiAlias'; $g.InterpolationMode = 'HighQualityBicubic'
    $g.Clear([Drawing.Color]::Transparent)
    $g.FillRectangle($panel, 0, 0, $w, $h)
    $g.DrawString('Inventory', $fonts.title, $white, $pad - 2, 4)
    $g.DrawLine($line, 4, 29, $w - 4, 29)
    $g.DrawString($info, $fonts.info, $grey, $pad - 1, 31)
    $y = 48; $prev = 'missing'
    $more = { param($n, $brush) $g.DrawString("... and $n more", $fonts.info, $brush, $pad + $ringD + 8, $y) }
    foreach ($r in $rows) {
        if ($r.kind -ne $prev) {   # end of the missing part: its "... more", then a gap
            if ($data.more) { & $more $data.more $grey; $y += 18; $data.more = 0 }
            $y += 6; $prev = $r.kind
        }
        $img = Get-Icon $r.cls
        if ($img) { $g.DrawImage($img, $pad + ($ringD - $icon) / 2, $y + 1 + ($ringD - $icon) / 2, $icon, $icon) }
        $x = $pad + $ringD + 8
        $g.DrawString("$($r.name):", $fonts.row, $white, $x, $y + 3, $exact)
        $num = $(if ($r.kind -eq 'surplus') { '+' } else { '' }) + $r.n
        $g.DrawString($num, $fonts.row, $colors[[string]$r.kind], $x + $g.MeasureString("$($r.name):", $fonts.row, 999, $exact).Width + 5, $y + 3, $exact)   # right after the label, as on the game's signs
        $y += $rowH
    }
    if ($data.more) { & $more $data.more $grey; $y += 18 }
    if ($data.moreSurplus) { & $more $data.moreSurplus $colors.surplus }
    $g.Dispose()

    # curved like the game's HUD: it sits on a screen bent around you, so towards the right edge everything
    # grows taller around the middle of the SCREEN. Above the middle edges rise to the right, below they fall,
    # edges stay straight. Measured on the game's objective panel: ~0.2 / screen height per pixel of width.
    $screen = [Windows.Forms.Screen]::PrimaryScreen.Bounds
    $k = 0.35 / $screen.Height   # a bit more than measured (0.2), so the panel itself shows the bend
    $cy = $screen.Height / 2
    $y0 = [Math]::Max($screen.Height * 0.2, $screen.Height * 0.82 - $h)   # flat panel's top on screen: bottom just above the game's key hints (~84 %), never into the objective panel (~19 %)
    $f = 1 + $k * $w   # the right edge's growth
    $topS = [Math]::Min($y0, $cy + ($y0 - $cy) * $f); $botS = [Math]::Max($y0 + $h, $cy + ($y0 + $h - $cy) * $f)
    $H = [int][Math]::Ceiling($botS - $topS) + 1
    $script:panelY = [int]$topS
    $out = New-Object Drawing.Bitmap $w, $H, ([Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [Drawing.Graphics]::FromImage($out)
    $g.Clear([Drawing.Color]::Transparent); $g.InterpolationMode = 'HighQualityBilinear'; $g.PixelOffsetMode = 'Half'
    for ($x = 0; $x -lt $w; $x++) {
        $fx = 1 + $k * $x
        $top = $cy + ($y0 - $cy) * $fx - $topS
        $dest = New-Object Drawing.RectangleF($x, $top, 1, ($h * $fx))
        $g.DrawImage($flat, $dest, (New-Object Drawing.RectangleF($x, 0, 1, $h)), [Drawing.GraphicsUnit]::Pixel)
    }
    $g.Dispose(); $flat.Dispose()
    $out
}
function Show-Status {
    $data = if (Test-Path $Json) { Get-Content $Json -Raw -Encoding UTF8 | ConvertFrom-Json } else { $null }
    $old = $script:bmp
    $script:bmp = New-Panel $data
    if ($old) { $old.Dispose() }
    $script:alpha = -1   # push the new picture on the next tick
}
if ($Preview) {   # the panel over the two backgrounds of the game screenshot, dark and light
    $data = Get-Content $Json -Raw -Encoding UTF8 | ConvertFrom-Json
    $p = New-Panel $data
    $bg = New-Object Drawing.Bitmap ($p.Width + 80), ($p.Height + 80)
    $g = [Drawing.Graphics]::FromImage($bg)
    $g.Clear([Drawing.Color]::FromArgb(222, 222, 238))
    $g.FillPolygon((New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(62, 40, 30))), [Drawing.Point[]]@((New-Object Drawing.Point 0, 0), (New-Object Drawing.Point 140, 0), (New-Object Drawing.Point 260, $bg.Height), (New-Object Drawing.Point 0, $bg.Height)))
    $g.DrawImage($p, 40, 40)
    $g.Dispose(); $bg.Save($Preview); exit
}
Show-Status

# Clicks pass through the window (WS_EX_TRANSPARENT), not in Alt+Tab (WS_EX_TOOLWINDOW)
# WS_EX_LAYERED: the picture brings its own transparency (UpdateLayeredWindow), no Opacity
$f.Add_Shown({ [void][Win]::SetWindowLong($f.Handle, -20, ([Win]::GetWindowLong($f.Handle, -20) -bor 0x800A0)); $script:alpha = -1 })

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
$script:fg = [IntPtr]::Zero; $script:game = $false; $script:px = 0; $script:py = 0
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
    $a = if ($script:game -and $script:shown) { 255 } else { 0 }   # faded out instead of Hide/Show: never steals focus from the game
    $screen = [Windows.Forms.Screen]::PrimaryScreen.Bounds
    $x = $screen.Right - $script:bmp.Width - 20; $y = $screen.Top + $script:panelY   # right edge; the height comes with the picture, see New-Panel
    if ($a -ne $script:alpha -or $x -ne $script:px -or $y -ne $script:py) {
        $script:alpha = $a; $script:px = $x; $script:py = $y
        [void][Win]::Push($f.Handle, $script:bmp, $x, $y, [byte]$a)
    }
    if ($a) { [void][Win]::SetWindowPos($f.Handle, [IntPtr](-1), 0, 0, 0, 0, 0x13) }   # back on top, without focus
})
$v.Start()
$f.Add_FormClosed({ $t.Stop(); $v.Stop(); $tray.Dispose(); Stop-Process -Id $script:node.Id -Force -ErrorAction SilentlyContinue })
[Windows.Forms.Application]::Run($f)
