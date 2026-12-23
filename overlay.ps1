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
if (Test-Path "$Dir\node\node.exe") { $env:Path = "$Dir\node;$env:Path" }   # the installer's own Node.js
$first = $false
$mutex = New-Object Threading.Mutex($true, 'ficsit-inventur-overlay', [ref]$first)
if (-not $first -and -not $Preview) { exit }   # already running: no second overlay

function Start-Check {
    Start-Process node "`"$Dir\inventur.mjs`" --watch" -WorkingDirectory $Dir -WindowStyle Hidden -PassThru
}
$script:node = Start-Check
$script:last = $null

$f = New-Object Windows.Forms.Form
$f.FormBorderStyle = 'None'; $f.ShowInTaskbar = $false; $f.TopMost = $true
$f.StartPosition = 'Manual'; $f.Location = New-Object Drawing.Point(-32000, -32000); $f.Size = New-Object Drawing.Size(1, 1)   # off screen until the first picture

$Json   = Join-Path $Dir 'status.json'
$Icons  = Join-Path $Dir 'icons64'
$bold   = [Drawing.FontStyle]::Bold
$fonts  = @{
    head  = New-Object Drawing.Font('Segoe UI', 11.5, $bold)   # "Objective: Complete Phase 3"
    small = New-Object Drawing.Font('Segoe UI', 8.5, $bold)    # "Pod will return in: ..."
    row   = New-Object Drawing.Font('Segoe UI', 10, $bold)
}
$white  = New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(250, 250, 250))
$orange = [Drawing.Color]::FromArgb(236, 142, 52)
$colors = @{
    missing = New-Object Drawing.SolidBrush $orange
    surplus = New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(120, 195, 255))
}
$panel  = New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(160, 20, 20, 22))   # the HUD: neutral dark grey, 63 % (measured: sky 120,160,210 shows as 58,70,88)
$line   = New-Object Drawing.Pen $orange, 2
$en     = [Globalization.CultureInfo]::GetCultureInfo('en-US')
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
# Drawn like the game's objective panel: slate blue blocks, an orange label and white text over an orange
# line; a list with a small light tile for the icon, the name, and the count (missing orange, too much blue).
# Flat first, then curved like the HUD.
function New-Panel($data) {
    $rows = @(if ($data) { $data.rows })
    # preset and tier are not always there (own presets, "auto": false)
    if ($data -and $data.title -match 'as of ([^,)]+)(?:, ([^,)]+))?(?:, tier (\d+))?') { $time = $Matches[1]; $sub = (Get-Culture).TextInfo.ToTitleCase("$($Matches[2])") + $(if ($Matches[3]) { ", Tier $($Matches[3])" }) }
    else { $time = ''; $sub = $(if (-not $data) { 'loading ...' } elseif ($data.title -like 'Error*') { 'error, see status.txt' } else { '' }) }
    $missing = @($rows | Where-Object kind -eq 'missing'); $surplus = @($rows | Where-Object kind -eq 'surplus')
    $rowH = 26; $tile = 22; $pad = 12
    $exact = [Drawing.StringFormat]::GenericTypographic
    $num = { param($r) $(if ($r.kind -eq 'surplus') { '+' } else { '' }) + [string]::Format($en, '{0:N0}', [int]$r.n) }
    $measure = [Drawing.Graphics]::FromImage((New-Object Drawing.Bitmap 1, 1))
    $w = 240
    foreach ($r in $rows) { $w = [Math]::Max($w, 2 * $pad + $tile + 10 + $measure.MeasureString("$($r.name): $(& $num $r)", $fonts.row, 999, $exact).Width + 8) }
    foreach ($t in @("Missing: $sub", 'Too Much: Put Away')) { $w = [Math]::Max($w, $measure.MeasureString($t, $fonts.head, 999, $exact).Width + 2 * $pad + 10) }
    $w = [int]$w; $measure.Dispose()
    $h1 = 40 + $missing.Count * $rowH + $(if ($data.more) { 18 } else { 0 }) + 6
    $h2 = 26 + $(if ($surplus.Count) { 34 + $surplus.Count * $rowH + $(if ($data.moreSurplus) { 18 } else { 0 }) } else { 0 }) + 4
    $h = [int]($h1 + 3 + $h2)
    $flat = New-Object Drawing.Bitmap $w, $h, ([Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [Drawing.Graphics]::FromImage($flat)
    $g.TextRenderingHint = 'AntiAliasGridFit'; $g.SmoothingMode = 'AntiAlias'; $g.InterpolationMode = 'HighQualityBicubic'
    $g.Clear([Drawing.Color]::Transparent)
    $center = { param($text, $font, $brush, $y) $g.DrawString($text, $font, $brush, ($w - $g.MeasureString($text, $font, 999, $exact).Width) / 2, $y, $exact) }
    # "Label: text" centred, label orange, text white, the orange line under it
    $header = { param($label, $text, $y)
        $lw = $g.MeasureString("$label ", $fonts.head, 999, $exact).Width; $tw = $g.MeasureString($text, $fonts.head, 999, $exact).Width
        $x = ($w - $lw - $tw) / 2
        $g.DrawString("$label ", $fonts.head, (New-Object Drawing.SolidBrush $orange), $x, $y, $exact)
        $g.DrawString($text, $fonts.head, $white, $x + $lw, $y, $exact)
        $g.DrawLine($line, 8, $y + 24, $w - 8, $y + 24)
    }
    $tiles = { param($list, $y)
        foreach ($r in $list) {
            $rect = New-Object Drawing.Rectangle($pad, [int]$y, $tile, $tile)
            $grad = New-Object Drawing.Drawing2D.LinearGradientBrush($rect, [Drawing.Color]::FromArgb(226, 229, 233), [Drawing.Color]::FromArgb(176, 182, 189), 90)
            $g.FillRectangle($grad, $rect); $grad.Dispose()
            $img = Get-Icon $r.cls
            if ($img) { $g.DrawImage($img, $pad + 1, [int]$y + 1, $tile - 2, $tile - 2) }
            $x = $pad + $tile + 10
            $g.DrawString("$($r.name):", $fonts.row, $white, $x, $y + 3, $exact)
            $g.DrawString((& $num $r), $fonts.row, $colors[[string]$r.kind], $x + $g.MeasureString("$($r.name):", $fonts.row, 999, $exact).Width + 5, $y + 3, $exact)
            $y += $rowH
        }
    }
    # block 1: what is missing
    $g.FillRectangle($panel, 0, 0, $w, $h1)
    & $header 'Missing:' $sub 6
    & $tiles $missing 38
    if ($data.more) { & $center "... and $($data.more) more" $fonts.small $white ($h1 - 22) }
    # block 2, after a thin gap: as of, and what is too much
    $y2 = $h1 + 3
    $g.FillRectangle($panel, 0, $y2, $w, $h2)
    & $center $(if ($time) { "As of: $time" } else { $sub }) $fonts.small $white ($y2 + 6)
    if ($surplus.Count) {
        & $header 'Too Much:' 'Put Away' ($y2 + 24)
        & $tiles $surplus ($y2 + 56)
        if ($data.moreSurplus) { & $center "... and $($data.moreSurplus) more" $fonts.small $colors.surplus ($y2 + $h2 - 20) }
    }
    $g.Dispose()

    # curved like the game's HUD: it sits on a screen bent around you. A column at screen x is stretched around
    # the middle of the screen by 1 + 0.125 * u^2 (u: distance from the middle, 1 at the edge), so the bend grows
    # towards the edge. Fits the objective panel (right edge ~7 % taller) and the key hints alike.
    $screen = [Windows.Forms.Screen]::PrimaryScreen.Bounds
    $s = 0.75   # drawn large for sharp text, shown at 75 %
    $outW = [int]($w * $s); $h0 = $h; $h = $h * $s   # not $outW: that is $w
    $cx = $screen.Width / 2; $cy = $screen.Height / 2
    $left = $screen.Width - $outW - [int]($screen.Width * 0.01)   # where the panel sits, see the 50 ms timer
    $u = { param($x) 1 + 0.125 * [Math]::Pow(($left + $x - $cx) / $cx, 2) }
    $base = & $u 0
    $F = { param($x) (& $u $x) / $base }   # relative to the left edge, so the panel keeps its size
    $fR = & $F $outW; $fL = 1
    # flat top: the curved bottom ends just above the key hints (~84 %), the top stays below the objective panel (~28 %)
    $y0 = [Math]::Max($cy + ($screen.Height * 0.29 - $cy) / $fR, $cy + ($screen.Height * 0.82 - $cy) / $fR - $h)
    $tops = @(($cy + ($y0 - $cy) * $fL), ($cy + ($y0 - $cy) * $fR)); $bots = @(($cy + ($y0 + $h - $cy) * $fL), ($cy + ($y0 + $h - $cy) * $fR))
    $topS = [Math]::Min($tops[0], $tops[1]); $botS = [Math]::Max($bots[0], $bots[1])
    $outH = [int][Math]::Ceiling($botS - $topS) + 1   # not $H: PowerShell names ignore case, that is $h
    $script:panelY = [int]$topS
    $out = New-Object Drawing.Bitmap $outW, $outH, ([Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [Drawing.Graphics]::FromImage($out)
    $g.Clear([Drawing.Color]::Transparent); $g.InterpolationMode = 'HighQualityBilinear'; $g.PixelOffsetMode = 'Half'
    for ($x = 0; $x -lt $outW; $x++) {
        $fx = & $F $x
        $top = $cy + ($y0 - $cy) * $fx - $topS
        $dest = New-Object Drawing.RectangleF($x, $top, 1, ($h * $fx))
        $g.DrawImage($flat, $dest, (New-Object Drawing.RectangleF(($x / $s), 0, (1 / $s), $h0)), [Drawing.GraphicsUnit]::Pixel)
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
            if (-not $s) { return }   # broken JSON: leave the file alone
            $s | Add-Member preset ($sender.Tag) -Force
            [IO.File]::WriteAllText($Cfg, ($s | ConvertTo-Json -Depth 10))   # UTF-8 without BOM
        })
        $item.Tag = $n; $item.Checked = ($n -eq $current)
    }
    [void]$menu.Items.Add('-')
    [void]$menu.Items.Add('Settings', $null, { Start-Process notepad "`"$Cfg`"" })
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
    $x = $screen.Right - $script:bmp.Width - [int]($screen.Width * 0.01); $y = $screen.Top + $script:panelY   # close to the right edge; the height comes with the picture, see New-Panel
    if ($a -ne $script:alpha -or $x -ne $script:px -or $y -ne $script:py) {
        $script:alpha = $a; $script:px = $x; $script:py = $y
        [void][Win]::Push($f.Handle, $script:bmp, $x, $y, [byte]$a)
    }
    if ($a) { [void][Win]::SetWindowPos($f.Handle, [IntPtr](-1), 0, 0, 0, 0, 0x13) }   # back on top, without focus
})
$v.Start()
$f.Add_FormClosed({
    # why it ended: UserClosing (Quit in the tray), WindowsShutDown, TaskManagerClosing, ...
    [IO.File]::AppendAllText((Join-Path $Dir 'ficsit-inventur.log'), "$([DateTime]::UtcNow.ToString('o')) overlay closed ($($_.CloseReason))`n")
    $t.Stop(); $v.Stop(); $tray.Dispose(); Stop-Process -Id $script:node.Id -Force -ErrorAction SilentlyContinue
})
[Windows.Forms.Application]::Run($f)
