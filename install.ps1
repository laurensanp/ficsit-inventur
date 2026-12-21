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
        Where-Object { $_.CommandLine -and $_.CommandLine.Contains($Dir) -and $_.ProcessId -ne $PID } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
}

function Start-App { Start-Process wscript "`"$Dir\start.vbs`"" -WorkingDirectory $Dir }

function New-Link($Pfad) {
    $l = (New-Object -ComObject WScript.Shell).CreateShortcut($Pfad)
    $l.TargetPath = 'wscript.exe'; $l.Arguments = "`"$Dir\start.vbs`""; $l.WorkingDirectory = $Dir; $l.Save()
}

# The game folder: Steam (all libraries), then Epic, then the one in settings.json, else ask.
function Find-Game {
    $found = @()
    $steam = (Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction SilentlyContinue).SteamPath
    if ($steam) {
        $libs = @($steam)
        $vdf = Join-Path $steam 'steamapps\libraryfolders.vdf'
        if (Test-Path $vdf) { $libs += Select-String -Path $vdf -Pattern '"path"\s+"(.+)"' | ForEach-Object { $_.Matches[0].Groups[1].Value -replace '\\\\', '\' } }
        $found += $libs | ForEach-Object { Join-Path $_ 'steamapps\common\Satisfactory' }
    }
    $epic = Join-Path $env:ProgramData 'Epic\EpicGamesLauncher\Data\Manifests'
    if (Test-Path $epic) {
        $found += Get-ChildItem $epic -Filter *.item | ForEach-Object { try { Get-Content $_.FullName -Raw | ConvertFrom-Json } catch {} } |
            Where-Object { $_.DisplayName -like 'Satisfactory*' } | ForEach-Object { $_.InstallLocation }
    }
    if (Test-Path $Cfg) { $found += (Get-Content $Cfg -Raw | ConvertFrom-Json).gameFolder }
    $game = $found | Where-Object { $_ -and (Test-Path (Join-Path $_ 'FactoryGame')) } | Select-Object -First 1
    while (-not $game) {
        $game = Read-Host 'Satisfactory folder not found. Paste its path (empty = skip the mod)'
        if (-not $game) { return $null }
        if (-not (Test-Path (Join-Path $game 'FactoryGame'))) { Write-Host 'No FactoryGame folder in there.'; $game = $null }
    }
    return $game
}

# The client mod and the Satisfactory Mod Loader (SML) it needs, into <game>\FactoryGame\Mods.
# SML stays as it is if already there (e.g. from the Satisfactory Mod Manager).
function Install-Mod($Game) {
    while (Get-Process -Name 'FactoryGame*' -ErrorAction SilentlyContinue) {
        if ((Read-Host 'Satisfactory is running. Close it, then press Enter (s = skip the mod)') -eq 's') { return }
    }
    $mods = Join-Path $Game 'FactoryGame\Mods'
    New-Item -ItemType Directory -Force $mods | Out-Null
    $tmp = Join-Path $env:TEMP "$Name-mod"
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force $tmp | Out-Null
    try {
        if (-not (Test-Path (Join-Path $mods 'SML'))) {
            Write-Host 'Downloading the Satisfactory Mod Loader ...'
            Invoke-WebRequest 'https://github.com/satisfactorymodding/SatisfactoryModLoader/releases/latest/download/SML-Windows.zip' -OutFile "$tmp\sml.zip"
            Expand-Archive "$tmp\sml.zip" (Join-Path $mods 'SML') -Force
        }
        Write-Host 'Downloading the mod ...'
        try { Invoke-WebRequest "https://github.com/$Repo/releases/latest/download/FicsitInventur-Windows.zip" -OutFile "$tmp\mod.zip" }
        catch { Write-Host 'The mod is not in the latest release yet, skipped. The overlay stays empty until it is installed.' -ForegroundColor Yellow; return }
        Remove-Item -Recurse -Force (Join-Path $mods 'FicsitInventur') -ErrorAction SilentlyContinue
        Expand-Archive "$tmp\mod.zip" (Join-Path $mods 'FicsitInventur') -Force
        Write-Host "Mod installed into $mods"
    } finally { Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue }
}

function Install-App {
    if (-not (Get-Command node -ErrorAction SilentlyContinue)) {
        Write-Host 'Installing Node.js ...'
        winget install --id OpenJS.NodeJS.LTS -e --scope user --silent --accept-package-agreements --accept-source-agreements | Out-Null
        $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
        if (-not (Get-Command node -ErrorAction SilentlyContinue)) { throw 'Node.js is missing and could not be installed.' }
    }
    New-Item -ItemType Directory -Force $Dir | Out-Null
    $tmp = Join-Path $env:TEMP "$Name-setup"
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force $tmp | Out-Null
    Write-Host "Downloading $Name ..."
    Invoke-WebRequest "https://github.com/$Repo/archive/refs/heads/main.zip" -OutFile "$tmp\src.zip"
    Expand-Archive "$tmp\src.zip" $tmp -Force
    Copy-Item -Recurse -Force (Join-Path $tmp "$Name-main\*") $Dir   # settings.json is not in the repo, so it stays
    Remove-Item -Recurse -Force $tmp
    Get-ChildItem $Dir -File | ForEach-Object { $_.LastWriteTime = Get-Date }   # fresh timestamps for the update check
    Write-Host 'Installing packages ...'
    Push-Location $Dir
    try { npm.cmd install --omit=dev --no-audit --no-fund --loglevel=error; if ($LASTEXITCODE) { throw 'npm install failed.' } }
    finally { Pop-Location }
    node "$Dir\inventur.mjs" --settings
    $game = Find-Game
    if ($game) { node "$Dir\inventur.mjs" --game $game; Install-Mod $game }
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
    Start-Process notepad $Cfg   # no -Wait: the overlay reloads settings.json on its own
}

if (Test-Path (Join-Path $Dir 'inventur.mjs')) {
    Write-Host "$Name is installed."
    Write-Host '[1] Update  [2] Settings  [3] Uninstall  [0] Cancel'
    switch (Read-Host 'Choice') {
        '1' { Stop-App; Install-App; Start-App; Write-Host 'Updated and restarted.' }
        '2' { Start-Process notepad $Cfg -Wait; Stop-App; Start-App; Write-Host 'Overlay restarted with the new settings.' }
        '3' {
            Stop-App
            $game = if (Test-Path $Cfg) { (Get-Content $Cfg -Raw | ConvertFrom-Json).gameFolder }
            if ($game -and (Test-Path (Join-Path $game 'FactoryGame\Mods\FicsitInventur'))) {
                Remove-Item -Recurse -Force (Join-Path $game 'FactoryGame\Mods\FicsitInventur')
                Write-Host 'Mod removed. SML stays, other mods may need it.'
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
    Write-Host ''
    Write-Host 'Done. The overlay now starts with Windows and shows at the top right whenever Satisfactory is in front.' -ForegroundColor Green
    Write-Host 'Satisfactory must run in "Borderless Window" mode, otherwise the overlay stays hidden.'
}
}
