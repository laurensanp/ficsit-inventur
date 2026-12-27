# Building the client mod

The mod `FicsitInventur` reads your pioneer's inventory and the bought schematics in the game and writes them every 2 seconds
(only on changes) to `%LOCALAPPDATA%\ficsit-inventur\inventory.json`. The refill and upload buttons in the inventory move items out of and into the
Dimensional Depot with the game's own server calls, the same ones as dragging them by hand. `RequiredOnRemote: false`: the server needs neither the mod nor SML.

It is built with the Satisfactory modding setup (the SML starter project), roughly following the
[official guide](https://docs.ficsit.app/satisfactory-modding/latest/Development/BeginnersGuide/dependencies.html).
Tested with game 1.2.5.3, SML 3.12.1, engine 5.6.1-CSS, Wwise 2025.1.6.9117.

## 1. One-time setup

1. **Visual Studio 2022**, in the Visual Studio Installer under "Modify":
   - Workloads: ".NET desktop development", "Desktop development with C++", "Game development with C++"
   - Individual components: "MSVC v143 - VS 2022 C++ x64/x86 build tools (v14.38-17.8)", ".NET 8.0 Runtime (LTS)", ".NET Framework 4.8.1 SDK"
2. **Link GitHub to Epic**, otherwise there is no access to the engine:
   [ue-on-github](https://www.unrealengine.com/en-US/ue-on-github), then [linker.ficsit.app](https://linker.ficsit.app/link).
   It worked if https://github.com/EpicGames/UnrealEngine is not a 404 for you.
3. **Modding engine (Unreal 5.6.1-CSS)** from https://github.com/satisfactorymodding/UnrealEngine/releases/latest:
   put `UnrealEngine-CSS-Editor-Win64-1.bin`, `-2.bin`, `-3.bin` and `UnrealEngine-CSS-Editor-Win64.exe` in one folder and run the `.exe` as administrator.
4. **Wwise** (required, even without sound): Audiokinetic Launcher, version **2025.1.6.9117**, packages "Authoring" + "SDK (C++)",
   platforms Linux and Windows (VS 2019, VS 2022), no plug-ins.
5. **Clone the starter project** (not into Desktop/Documents/OneDrive):
   ```powershell
   git clone --depth 1 -b master https://github.com/satisfactorymodding/SatisfactoryModLoader C:\Modding\SatisfactoryModLoader
   ```
6. In the Wwise Launcher, tab Unreal Engine, "Open other": `C:\Modding\SatisfactoryModLoader\FactoryGame.uproject`.
   "Integrate Wwise in Project…", filter "All", version 2025.1.6.9117, leave "Wwise Project" empty, "Integrate".
   No soundbanks needed.

## 2. Link the mod into the starter project

A junction instead of a copy, so the code stays in the repo:

```powershell
New-Item -ItemType Junction -Path C:\Modding\SatisfactoryModLoader\Mods\FicsitInventur -Target $HOME\git\ficsit-inventur\mod\FicsitInventur
```

## 3. Build

Editor first (about 10 minutes the first time), then package the mod for the game client:

```powershell
& "C:\Program Files\Unreal Engine - CSS\Engine\Build\BatchFiles\Build.bat" FactoryEditor Win64 Development -project="C:\Modding\SatisfactoryModLoader\FactoryGame.uproject" -WaitMutex
```

```powershell
& "C:\Program Files\Unreal Engine - CSS\Engine\Build\BatchFiles\RunUAT.bat" -ScriptsForProject="C:\Modding\SatisfactoryModLoader\FactoryGame.uproject" PackagePlugin -Project="C:\Modding\SatisfactoryModLoader\FactoryGame.uproject" -dlcname=FicsitInventur -merge -build -clientconfig=Shipping -platform=Win64 -nocompileeditor -installed
```

The result is `C:\Modding\SatisfactoryModLoader\Saved\ArchivedPlugins\FicsitInventur\FicsitInventur-Windows.zip`.

## 4. Install into the game

With the game closed. SML from its [release](https://github.com/satisfactorymodding/SatisfactoryModLoader/releases) (`SML-Windows.zip`) or through the [Satisfactory Mod Manager](https://smm.ficsit.app):

```powershell
$mods = "C:\Program Files (x86)\Steam\steamapps\common\Satisfactory\FactoryGame\Mods"
Expand-Archive SML-Windows.zip "$mods\SML" -Force
Expand-Archive C:\Modding\SatisfactoryModLoader\Saved\ArchivedPlugins\FicsitInventur\FicsitInventur-Windows.zip "$mods\FicsitInventur" -Force
```

The main menu then shows "Mod Loader v3.12.1" and "Mods 2 loaded".

## 5. Test

Join your server through **Server Manager** (not "Join game directly": dedicated servers refuse that with "Encryption token missing"), wait a few seconds:

```powershell
Get-Content $env:LOCALAPPDATA\ficsit-inventur\inventory.json
```

To remove it: delete the `FicsitInventur` folder in the game's `Mods` folder.
