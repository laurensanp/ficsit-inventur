# ficsit-inventur: install, update, settings, uninstall
#   irm https://raw.githubusercontent.com/laurensanp/ficsit-inventur/main/install.ps1 | iex
& {
$version = '0.11.4'   # same as the release tag; Stellwerk reads this line
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$Name    = 'ficsit-inventur'
$Repo    = 'laurensanp/ficsit-inventur'
$Dir     = Join-Path $env:LOCALAPPDATA $Name
$Cfg     = Join-Path $Dir 'settings.json'
$Startup = Join-Path ([Environment]::GetFolderPath('Startup')) "$Name.lnk"
$Menu    = Join-Path ([Environment]::GetFolderPath('Programs')) "$Name.lnk"

function Stop-App {
    Get-CimInstance Win32_Process -Filter "Name = 'node.exe' or Name = 'powershell.exe'" |
        Where-Object { $_.CommandLine -and $_.CommandLine.Contains("$Dir\") -and $_.ProcessId -ne $PID } |
        Sort-Object Name -Descending |   # the overlay first, it restarts node
        ForEach-Object {
            Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue
            Wait-Process -Id $_.ProcessId -Timeout 10 -ErrorAction SilentlyContinue   # until then it locks its folder
        }
}

function Start-App { Start-Process wscript "`"$Dir\start.vbs`"" -WorkingDirectory $Dir }

function New-Link($Pfad) {
    $l = (New-Object -ComObject WScript.Shell).CreateShortcut($Pfad)
    $l.TargetPath = 'wscript.exe'; $l.Arguments = "`"$Dir\start.vbs`""; $l.WorkingDirectory = $Dir; $l.Save()
}

# The game folder: the one in settings.json, then Steam (all libraries), then Epic. No questions asked.
# Paths are joined as text: Join-Path stops on a drive that is not plugged in.
function Find-Game {
    $found = @()
    if (Test-Path $Cfg) { try { $found += (Get-Content $Cfg -Raw -Encoding UTF8 | ConvertFrom-Json).gameFolder } catch { Write-Host 'settings.json is not valid JSON, please check it.' -ForegroundColor Yellow } }
    $steam = (Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction SilentlyContinue).SteamPath
    if ($steam) {
        $libs = @($steam)
        $vdf = "$steam\steamapps\libraryfolders.vdf"
        if (Test-Path $vdf) { $libs += Select-String -Path $vdf -Pattern '"path"\s+"(.+)"' | ForEach-Object { $_.Matches[0].Groups[1].Value -replace '\\\\', '\' } }
        $found += $libs | ForEach-Object { "$_\steamapps\common\Satisfactory" }
    }
    $epic = "$env:ProgramData\Epic\EpicGamesLauncher\Data\Manifests"
    if (Test-Path $epic) {
        $found += Get-ChildItem $epic -Filter *.item | ForEach-Object { try { Get-Content $_.FullName -Raw -Encoding UTF8 | ConvertFrom-Json } catch {} } |
            Where-Object { $_.DisplayName -like 'Satisfactory*' } | ForEach-Object { $_.InstallLocation }
    }
    # the .exe, not only the folder: mods stay behind when the game is moved or uninstalled, and the dedicated server has no FactoryGame*.exe
    $found | Where-Object { $_ -and (Test-Path "$_\FactoryGame*.exe") } | Select-Object -First 1 | ForEach-Object { $_.TrimEnd('\', '/') }
}

function Wait-GameClosed {
    if (Get-Process -Name 'FactoryGame*' -ErrorAction SilentlyContinue) {
        Write-Host 'Waiting for Satisfactory to close ...' -ForegroundColor Yellow
        while (Get-Process -Name 'FactoryGame*' -ErrorAction SilentlyContinue) { Start-Sleep 2 }
    }
}

# The client mod and the Satisfactory Mod Loader (SML) it needs, into <game>\FactoryGame\Mods.
# SML stays as it is if already there (e.g. from the Satisfactory Mod Manager).
# Unpacked and checked next to Mods, then swapped by renaming; if that fails the previous mod goes back.
function Install-Mod($Game) {
    Wait-GameClosed
    $mods = "$Game\FactoryGame\Mods"
    $tmp = "$Game\$Name-setup"
    $old = "$Game\$Name-old"   # the previous mod, until the new one is in place
    if ((Test-Path $old) -and -not (Test-Path "$mods\FicsitInventur")) { Move-Item $old "$mods\FicsitInventur" }   # the last install was cut off
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force $tmp, $mods | Out-Null
    try {
        Write-Host 'Downloading the mod ...'
        try { Invoke-WebRequest "https://github.com/$Repo/releases/latest/download/FicsitInventur-Windows.zip" -OutFile "$tmp\mod.zip" -UseBasicParsing }
        catch {
            if ([int]$_.Exception.Response.StatusCode -ne 404) { throw }
            Write-Host 'The mod is not in the latest release yet, skipped. Without it the overlay stays empty.' -ForegroundColor Yellow; return
        }
        Expand-Archive "$tmp\mod.zip" "$tmp\mod" -Force
        if (-not (Test-Path "$tmp\mod\FicsitInventur.uplugin")) { throw 'FicsitInventur-Windows.zip does not contain the mod.' }
        if (-not (Test-Path "$mods\SML\SML.uplugin")) {
            Write-Host 'Downloading the Satisfactory Mod Loader ...'
            Invoke-WebRequest 'https://github.com/satisfactorymodding/SatisfactoryModLoader/releases/latest/download/SML-Windows.zip' -OutFile "$tmp\sml.zip" -UseBasicParsing
            Expand-Archive "$tmp\sml.zip" "$tmp\sml" -Force
            if (-not (Test-Path "$tmp\sml\SML.uplugin")) { throw 'SML-Windows.zip does not contain SML.' }
            if (Test-Path "$mods\SML") { Move-Item "$mods\SML" "$tmp\sml-old" }
            Move-Item "$tmp\sml" "$mods\SML"
        }
        Wait-GameClosed   # it may have been started during the downloads
        if (Test-Path $old) { Remove-Item -Recurse -Force $old }
        if (Test-Path "$mods\FicsitInventur") { Move-Item "$mods\FicsitInventur" $old }
        try { Move-Item "$tmp\mod" "$mods\FicsitInventur" }
        catch { if (Test-Path $old) { Move-Item $old "$mods\FicsitInventur" }; throw }
        Remove-Item -Recurse -Force $old -ErrorAction SilentlyContinue
        Write-Host "Mod installed into $mods"
    } finally { Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue }
}

# After the overlay is installed and running: a problem with the mod never stops the overlay.
function Add-Mod {
    try {
        $game = Find-Game
        if (-not $game) { Write-Host 'Satisfactory not found, mod skipped. Put your game folder under "gameFolder" in the settings and run Update.' -ForegroundColor Yellow; return }
        node "$Dir\inventur.mjs" --game $game
        Install-Mod $game
    } catch { Write-Host "The mod was not installed: $_ Run Update to try again." -ForegroundColor Yellow }
}

function Install-App {
    New-Item -ItemType Directory -Force $Dir | Out-Null
    $tmp = Join-Path $env:TEMP "$Name-setup"
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force $tmp | Out-Null
    # Without a recent Node.js: an own copy in the install folder. winget only has the installer that needs admin rights.
    if (Test-Path "$Dir\node\node.exe") { $env:Path = "$Dir\node;$env:Path" }
    $node = try { [version](node -p process.versions.node) } catch {}
    if ($node -lt [version]'24.2') {
        Write-Host 'Downloading Node.js ...'
        $v = (Invoke-RestMethod 'https://nodejs.org/dist/index.json') | Where-Object lts | Select-Object -First 1 -ExpandProperty version
        Invoke-WebRequest "https://nodejs.org/dist/$v/node-$v-win-x64.zip" -OutFile "$tmp\node.zip" -UseBasicParsing
        Expand-Archive "$tmp\node.zip" "$tmp\node" -Force
        Remove-Item -Recurse -Force "$Dir\node" -ErrorAction SilentlyContinue
        Copy-Item -Recurse -Force "$tmp\node\node-$v-win-x64" "$Dir\node"
        $env:Path = "$Dir\node;$env:Path"
    }
    Write-Host "Downloading $Name ..."
    Invoke-WebRequest "https://github.com/$Repo/archive/refs/heads/main.zip" -OutFile "$tmp\src.zip" -UseBasicParsing
    Expand-Archive "$tmp\src.zip" $tmp -Force
    Get-ChildItem "$tmp\$Name-main" -Recurse -File | ForEach-Object { $_.LastWriteTime = Get-Date }   # fresh timestamps for the update check
    Copy-Item -Recurse -Force (Join-Path $tmp "$Name-main\*") $Dir   # settings.json is not in the repo, so it stays
    Remove-Item -Recurse -Force $tmp
    Write-Host 'Installing packages ...'
    Push-Location $Dir
    try { npm.cmd install --omit=dev --no-audit --no-fund --loglevel=error; if ($LASTEXITCODE) { throw 'npm install failed.' } }
    finally { Pop-Location }
    node "$Dir\inventur.mjs" --settings
    New-Link $Startup
    New-Link $Menu
}

function Set-Target {
    Write-Host ''
    Write-Host 'Reading your inventory from the mod ...'
    node "$Dir\inventur.mjs"   # without mod data this prints a hint instead of the template
    Write-Host ''
    Write-Host 'Now enter under "target" what you always want to carry, e.g. "Steel Beam": 200.' -ForegroundColor Green
    Write-Host 'Names as shown in the game. The list above is your current inventory, as a template.'
    Start-Process notepad "`"$Cfg`""   # no -Wait: the overlay reloads settings.json on its own
}

if (Test-Path (Join-Path $Dir 'inventur.mjs')) {
    Write-Host "$Name is installed."
    Write-Host '[1] Update  [2] Settings  [3] Uninstall  [0] Cancel'
    switch (Read-Host 'Choice') {
        '1' { Stop-App; try { Install-App } finally { Start-App }; Write-Host 'Updated and restarted.'; Add-Mod }
        '2' { Start-Process notepad "`"$Cfg`"" -Wait; Stop-App; Start-App; Write-Host 'Overlay restarted with the new settings.' }
        '3' {
            Stop-App
            $mod = "$(Find-Game)\FactoryGame\Mods\FicsitInventur"
            if (Test-Path "$mod\FicsitInventur.uplugin") {
                Wait-GameClosed
                try { Remove-Item -Recurse -Force $mod; Write-Host 'Mod removed. SML stays, other mods may need it.' }
                catch { Write-Host "Could not remove the mod, please delete $mod yourself: $_" -ForegroundColor Yellow }
            }
            Remove-Item -Force $Startup, $Menu -ErrorAction SilentlyContinue
            Remove-Item -Recurse -Force $Dir
            Write-Host "$Name was removed."
        }
        default { Write-Host 'Cancelled.' }
    }
} else {
    Install-App
    Start-App
    Set-Target
    Add-Mod
    Write-Host ''
    Write-Host 'Done. The overlay now starts with Windows and shows at the top right whenever Satisfactory is in front.' -ForegroundColor Green
    Write-Host 'Satisfactory must run in "Borderless Window" mode, otherwise the overlay stays hidden.'
}
}
