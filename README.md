# ficsit-inventur

Overlay for Satisfactory: shows at the right edge of the game what your inventory is missing (orange) and what you carry too much of (blue), each with its icon.
You set once what you always want to carry (say 200 Steel Beams, 500 Concrete), and the overlay tells you what you are short of right now.

## Install, update, settings, uninstall

In PowerShell:

```powershell
irm https://raw.githubusercontent.com/laurensanp/ficsit-inventur/main/install.ps1 | iex
```

The target list fills itself from your progress; the first run opens the settings in case you want to add your own items.
It also finds your game (Steam or Epic) and puts the client mod and the Satisfactory Mod Loader (SML) into `FactoryGame\Mods`, waiting until the game is closed. An SML you already have, say from the Satisfactory Mod Manager, stays as it is. Uninstall removes the mod but leaves SML. If the game is somewhere unusual, set `gameFolder` in the settings and run Update. Node.js 24.2 or newer is used if you have it, otherwise the installer puts its own copy into the install folder.
Run it again for `[1] Update  [2] Settings  [3] Uninstall  [0] Cancel`.

## How it works

- The client mod `FicsitInventur` (folder [`mod`](mod)) runs in your game and writes your pioneer's inventory, equipment slots included, to `%LOCALAPPDATA%\ficsit-inventur\inventory.json` whenever it changes. The server does not need the mod, and you need no admin password.
- The mod also writes which schematics your game has bought (milestones, MAM, alternates) and how many inventory slots you have. From the game's docs the overlay works out what to carry for what you are about to do. Pick the preset in the tray icon:
  - `build` (default): enough to build any one building of your build menu (Q) at any time, and more of what many buildings use. This minimum is never cut, not by the 2-stack limit and not by the free slots.
  - `milestones`: the cost of the milestones still open in your tier
  - `explore`: fuel, ammo and healing you can make
  - `all`: every part you can make, plus both of the above
  - your own presets from `presets` in the settings
- No automatic amount goes above 2 stacks. Only your progress decides what is on the list: a part counts when its recipe, a machine for it and all its ingredients are unlocked. Carrying something never puts it on the list; add it to `target` if you always want it. The list always fills your inventory up to 6 free slots: too much is cut, room that is left goes to whole stacks of the most-used building parts. It grows when you unlock more slots. Your own `target` entries come on top, in every preset.
- The overlay picks up the change within 2 seconds and shows what is missing, most-needed first (at most 12 lines), then the parts that take the most slots beyond your target (at most 10, with a count of the rest). The icons come from the Satisfactory wiki and are kept in the `icons` folder.
- Item names come from the docs the game ships (`CommunityResources\Docs\en-US.json`), so they match the game. Playing in another language: set `language`, for example `de`.
- The overlay shows only while Satisfactory is in front (checked every 50 ms), and clicks pass through it. **Insert** shows and hides it in the game; pick another key with `toggleKey`. Presets, Settings and Quit are in its tray icon.
- The mod needs the Satisfactory Mod Loader (SML) in your game; the installer sets up both. It takes the mod from `FicsitInventur-Windows.zip` in the latest release, so every release needs that file attached. To build it, see [mod/BUILD.md](mod/BUILD.md).

**Without the mod**, if you are an admin on the server: set `"source": "server"`. It then fetches the newest autosave every few minutes through the official dedicated server API (port 7777). That needs the admin password or an API token (`server.GenerateAPIToken` in the server console). The server certificate is pinned on the first connection; if it changes, the program stops before the password or token goes out.

**Satisfactory must run in "Borderless Window" display mode.** In real fullscreen no window can sit on top.

## Refill from and upload to the Dimensional Depot

The mod adds a small **Depot Refill** panel next to your inventory:

- **Refill** fills every item on your list up to one stack, and takes only what you are missing. What you carry in several stacks or have equipped counts.
- **Upload everything** sends all you carry to the depot, stack by stack through your upload slots, as far as the depot has room. It goes on when you close the inventory. Equipment (tools, weapons, the Factory Cart, what you wear, eat or heal with) stays with you, and so do items with a state of their own and what you pick up meanwhile. Items on your list go up too. Click again to stop.
- **My items** opens the list: click an item to put it on or take it off. It offers what is in the depot and what you carry.
- **Keep 25 % in depot**: this much of what the depot can hold of an item always stays in it, so refilling never empties it. Click to change it (0, 25, 50 or 75 %).
- Afterwards the panel shows for a few seconds what was added and what is still missing, and why (depot low or inventory full).

The list is kept in `refill.json` in the install folder. It is separate from the overlay's targets. The server does not need the mod.

## Settings (`settings.json`)

| Field | Meaning |
|---|---|
| `source` | `mod` (default) or `server` |
| `server` | Only with `source: server`: address with port, e.g. `my-server.example:7777` |
| `password` / `token` | Admin password or API token (the token wins) |
| `player` | Only with `source: server`: your player name, if several people play on the server |
| `certificate` | Pinned fingerprint of the server certificate; clear it after setting the server up again |
| `gameFolder` | Satisfactory install folder, for the item names |
| `language` | Language of the item names, a file name from `CommunityResources\Docs` (default `en-US`) |
| `minutes` | Only with `source: server`: how often to check again |
| `toggleKey` | Key that shows and hides the overlay in the game: `Insert` (default), `F8`, `Home`, ... (names as in .NET `Keys`) |
| `exclude` | Parts that never count, in any preset: `["Biomass", "Reanimated SAM"]`. FICSMAS (the winter event) never counts anyway |
| `auto` | `true` (default): build the target list from your progress (needs the mod) |
| `preset` | `build`, `milestones`, `explore`, `all` or one of your own (the tray icon switches it) |
| `presets` | Your own presets, used as they are: `{ "trains": { "Steel Beam": 500, "Steel Pipe": 300 } }` |
| `target` | Your own amounts, on top of or instead of the automatic ones: `{ "Steel Beam": 200, "Chainsaw": 1 }` |

The password and token (only with `source: server`) are stored in plain text in that file. Do not share the file.

## Development

```powershell
npm install
npm test
node inventur.mjs path\to\save.sav
```

`SAVE=path\to\file.sav npm test` also checks reading a real save.
