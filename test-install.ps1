# Runs install.ps1 like "irm | iex" does, in a sandbox: own LOCALAPPDATA, TEMP, startup folder and game folder,
# downloads, registry, processes and npm replaced. Touches nothing outside of its temp folder.
& {   # own scope: Expand-Archive and other modules keep the real commands
$ErrorActionPreference = 'Stop'
$box = Join-Path ([IO.Path]::GetTempPath()) "ficsit test $([char]0xFC) $PID"   # a space and an umlaut, like some user names
$ProgressPreference = 'SilentlyContinue'
$saved = $env:LOCALAPPDATA, $env:TEMP, $env:ProgramData, $env:Path
$script:fails = 0
function Check($what, $ok) { if ($ok) { "ok    $what" } else { "FAIL  $what"; $script:fails++ } }
function New-Zip($name, $files) {
    $d = "$box\src\$name"
    foreach ($f in $files.Keys) { New-Item -ItemType Directory -Force (Split-Path "$d\$f") | Out-Null; [IO.File]::WriteAllText("$d\$f", $files[$f]) }
    Compress-Archive "$d\*" "$box\$name.zip"
}
try {
    foreach ($d in 'local', 'temp', 'start', 'data\Epic\EpicGamesLauncher\Data\Manifests', 'steam\steamapps\common\Satisfactory\FactoryGame\Mods', 'epic server\FactoryGame') { New-Item -ItemType Directory -Force "$box\$d" | Out-Null }
    $env:LOCALAPPDATA = "$box\local"; $env:TEMP = "$box\temp"; $env:ProgramData = "$box\data"
    $dir = "$box\local\ficsit-inventur"; $game = "$box\Spiele f$([char]0xFC)r mich\Satisfactory"; $mods = "$game\FactoryGame\Mods"
    New-Item -ItemType Directory -Force "$game\FactoryGame" | Out-Null; New-Item "$game\FactoryGameEGS.exe" | Out-Null
    # Steam: only leftovers of a game that was moved away, and a library on a drive that is not there. Epic: the server, then the game.
    [IO.File]::WriteAllText("$box\steam\steamapps\libraryfolders.vdf", "`"path`"`t`t`"Q:\\\\Steam`"`n")
    $i = 0; foreach ($g in @(@('Satisfactory Dedicated Server', "$box\epic server"), @('Satisfactory', $game))) { [IO.File]::WriteAllText("$env:ProgramData\Epic\EpicGamesLauncher\Data\Manifests\$((++$i)).item", (@{ DisplayName = $g[0]; InstallLocation = $g[1] } | ConvertTo-Json)) }
    New-Zip 'mod' @{ 'FicsitInventur.uplugin' = '{}'; 'Binaries\a.dll' = 'new' }
    New-Zip 'sml' @{ 'SML.uplugin' = '{}' }
    New-Zip 'node' @{ 'node-v99.0.0-win-x64\node.exe' = 'x' }
    New-Item -ItemType Directory "$box\src\main\ficsit-inventur-main" -Force | Out-Null
    foreach ($f in 'inventur.mjs', 'overlay.ps1', 'start.vbs', 'package.json', 'install.ps1') { Copy-Item "$PSScriptRoot\$f" "$box\src\main\ficsit-inventur-main" }
    # The default gameFolder is the real Steam path: point it into the sandbox, or the test replaces the real mod
    $mjs = "$box\src\main\ficsit-inventur-main\inventur.mjs"
    $text = [IO.File]::ReadAllText($mjs) -replace "gameFolder: 'C:.*',", "gameFolder: 'Q:\\none',"
    if ($text -notmatch "gameFolder: 'Q:") { throw 'default gameFolder not replaced' }
    [IO.File]::WriteAllText($mjs, $text)
    Compress-Archive "$box\src\main\*" "$box\main.zip"
    New-Item -ItemType Junction "$box\node_modules" -Target "$PSScriptRoot\node_modules" | Out-Null

    # settings.json is there from the start, with a game folder in the sandbox (only leftovers in it, so the search goes on)
    New-Item -ItemType Directory $dir | Out-Null
    [IO.File]::WriteAllText("$dir\settings.json", (@{ gameFolder = "$box\steam\steamapps\common\Satisfactory"; password = 'keep me' } | ConvertTo-Json))

    # functions win over cmdlets and programs of the same name
    $global:t = @{ offline = $false; noMod = $true; noFiles = $false; badZip = $false; noMove = $false; oldNode = $false; running = 0; choice = ''; started = 0; asked = @() }
    function Invoke-WebRequest($Uri, $OutFile, [switch]$UseBasicParsing) {
        $t.asked += $Uri
        if ($t.offline) { throw 'no network' }
        $zip = switch -Wildcard ($Uri) { '*main.zip' { 'main' } '*SML-Windows.zip' { 'sml' } '*FicsitInventur-Windows.zip' { 'mod' } '*node-v99*' { 'node' } }
        if ($zip -eq 'mod' -and $t.noMod) { $e = New-Object Exception '404'; $e | Add-Member Response @{ StatusCode = 404 }; throw $e }
        if ($zip -eq 'mod' -and $t.noFiles) { throw 'connection lost' }
        if ($zip -eq 'mod' -and $t.badZip) { $zip = 'sml' }
        Copy-Item "$box\$zip.zip" $OutFile
    }
    # second lock: outside of the sandbox nothing exists, so no real game is ever found, written to or deleted
    function Test-Path($Path) { "$Path".StartsWith("$box\") -and (Microsoft.PowerShell.Management\Test-Path $Path) }
    foreach ($c in 'New-Item', 'Move-Item', 'Remove-Item', 'Copy-Item', 'Expand-Archive') {
        $real = (Get-Command $c -CommandType Cmdlet, Function).ModuleName + "\$c"
        Set-Item "function:$c" ([scriptblock]::Create("if (`$t.noMove -and '$c' -eq 'Move-Item' -and `$args[0] -like '*-setup\mod') { throw 'move failed' }; foreach (`$a in @(`$args | ForEach-Object { `$_ })) { if (`$a -is [string] -and `$a -match '^\w:' -and -not `$a.StartsWith(`"$box\`")) { throw `"outside of the sandbox: $c `$a`" } }; $real @args"))
    }
    function Invoke-RestMethod($Uri) { , @([pscustomobject]@{ version = 'v100.0.0'; lts = $false }, [pscustomobject]@{ version = 'v99.0.0'; lts = 'X' }) }
    function Get-ItemProperty { [pscustomobject]@{ SteamPath = "$box\steam" } }
    function Get-CimInstance { }
    function Get-Process { if ($t.running-- -gt 0) { 'FactoryGame' } }
    function Start-Sleep { }
    function Start-Process($FilePath) { if ($FilePath -eq 'wscript') { $t.started++ } }
    function Read-Host { $t.choice }
    function npm.cmd { $global:LASTEXITCODE = 0 }
    $realNode = (Get-Command node -CommandType Application | Select-Object -First 1).Source
    function node { if ($t.oldNode -and $args[0] -eq '-p') { '20.1.0' } else { & $realNode @args } }

    $code = [IO.File]::ReadAllText("$PSScriptRoot\install.ps1") -replace "\[Environment\]::GetFolderPath\('(\w+)'\)", "'$box\start'"
    function Run($choice) { $t.choice = $choice; $t.asked = @(); $t.started = 0; try { Invoke-Expression $code 6>&1 | Out-String -Width 500 } catch { "THROWN: $_" } }
    function Settings { [IO.File]::ReadAllText("$dir\settings.json") | ConvertFrom-Json }

    $out = Run
    Check 'first install, no mod in the release: overlay installed and started' ((Test-Path "$dir\inventur.mjs") -and (Test-Path "$box\start\ficsit-inventur.lnk") -and $t.started -eq 1 -and $out -match 'Done\.')
    Check 'clear message about the missing mod, SML not touched' ($out -match 'not in the latest release' -and -not (Test-Path "$mods\SML"))
    Check 'finds the real game, not leftovers, the server or a missing drive' ((Settings).gameFolder -eq $game)

    $s = Settings; $s.password = 'keep me'; [IO.File]::WriteAllText("$dir\settings.json", ($s | ConvertTo-Json))
    $old = [datetime]'2026-01-01'; [IO.File]::WriteAllText("$dir\inventory.json", '{}'); (Get-Item "$dir\inventory.json").LastWriteTime = $old
    New-Item -ItemType Directory "$mods\SML", "$mods\Other" -Force | Out-Null   # SML half unpacked, somebody else's mod
    $t.noMod = $false; $t.running = 3
    $out = Run '1'
    Check 'update waits for the game, installs mod and SML' ($out -match 'Waiting for Satisfactory' -and (Test-Path "$mods\FicsitInventur\Binaries\a.dll") -and (Test-Path "$mods\SML\SML.uplugin"))
    Check 'update keeps the settings and the time of the inventory' ((Settings).password -eq 'keep me' -and (Settings).gameFolder -eq $game -and (Get-Item "$dir\inventory.json").LastWriteTime -eq $old)
    Check 'files get fresh times' ((Get-Item "$dir\overlay.ps1").LastWriteTime -gt (Get-Date).AddMinutes(-5))
    Check 'nothing left behind in the game folder' (-not (Test-Path "$game\ficsit-inventur-setup"))

    $t.running = 0; [IO.File]::WriteAllText("$mods\FicsitInventur\Binaries\old.dll", 'old'); [IO.File]::WriteAllText("$mods\SML\mine", '')
    [void](Run '1')
    Check 'second update replaces the mod, leaves SML' (-not (Test-Path "$mods\FicsitInventur\Binaries\old.dll") -and (Test-Path "$mods\SML\mine") -and -not ($t.asked -match 'SML'))
    $t.noFiles = $true; $out = Run '1'; $t.noFiles = $false
    Check 'connection lost at the mod: said so, old mod stays, overlay runs' ($out -match 'not installed: connection lost' -and (Test-Path "$mods\FicsitInventur\FicsitInventur.uplugin") -and $t.started -eq 1)
    foreach ($bad in 'badZip', 'noMove') {
        $t[$bad] = $true; $out = Run '1'; $t[$bad] = $false
        Check "mod fails ($bad): the previous mod is back, nothing left behind" ($out -match 'not installed' -and (Test-Path "$mods\FicsitInventur\Binaries\a.dll") -and @(Get-ChildItem $game -Filter 'ficsit*').Count -eq 0)
    }
    Move-Item "$mods\FicsitInventur" "$game\ficsit-inventur-old"; $t.noMod = $true; [void](Run '1'); $t.noMod = $false
    Check 'cut off in the middle of the swap: the next run puts the previous mod back' (Test-Path "$mods\FicsitInventur\Binaries\a.dll")
    $t.offline = $true; $out = Run '1'; $t.offline = $false
    Check 'update without network: overlay starts again' ($t.started -eq 1 -and $out -match 'no network')
    $t.oldNode = $true; $out = Run '1'; $t.oldNode = $false
    Check 'old Node.js: own copy of the newest LTS in the install folder' (($t.asked -match 'v99.0.0/node-v99.0.0-win-x64.zip') -and (Test-Path "$dir\node\node.exe"))
    Remove-Item -Recurse "$dir\node"
    [void](Run '0')
    Check 'cancel changes nothing' ((Test-Path "$dir\inventur.mjs") -and $t.started -eq 0)

    [IO.File]::WriteAllText("$dir\settings.json", '{ broken')
    $out = Run '3'
    Check 'uninstall, even with broken settings: overlay, links and mod gone' (-not (Test-Path $dir) -and -not (Test-Path "$box\start\*") -and -not (Test-Path "$mods\FicsitInventur"))
    Check 'uninstall leaves SML and other mods' ((Test-Path "$mods\SML\SML.uplugin") -and (Test-Path "$mods\Other"))
} catch { "FAIL  $_ $($_.ScriptStackTrace)"; $script:fails++ }
finally {
    $env:LOCALAPPDATA, $env:TEMP, $env:ProgramData, $env:Path = $saved
    if (Test-Path "$box\node_modules") { [IO.Directory]::Delete("$box\node_modules") }   # only the junction
    Microsoft.PowerShell.Management\Remove-Item -Recurse -Force $box -ErrorAction SilentlyContinue
}
if ($script:fails) { "last output:`n$out" }
exit $script:fails
}
