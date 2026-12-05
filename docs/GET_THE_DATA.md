# Getting the game data

This port uses a **bring-your-own-data** model. EV Nova's base game data is
copyrighted and privately held (it was shareware, never released as freeware),
so it is **not** distributed with this project. You supply it from your own
legally-obtained copy. The port's job is to *read and run* your data.

> **Legal one-liner:** owning/registering EV Nova is fine; redistributing its
> data files is not. This repo never contains them (see `.gitignore`).

## 1. Get & register EV Nova (if you own it)

- EV Nova is no longer sold on any storefront (Ambrosia is defunct; not on
  Steam/GOG/App Store).
- **Easiest path — just want the data:** download the **Windows** build's
  `.zip` from <https://andrews05.github.io/evstuff/> and unzip it. No
  installing, no launching, no registration needed — the unzipped folder
  already contains the game's `.rez` data files, ready to import as-is.
- **If you also want to run the classic app** (e.g. on a Mac): the community
  **"EV Nova mod 4"** build runs on current macOS, including Apple Silicon —
  install it and launch it once to get its `Nova Files` folder. If you own
  the game, **Decoder Ring** — released 2023 by Ambrosia's former president
  Andrew Welch — generates a valid registration code for it on modern macOS
  (community-sanctioned for *registration*, not redistribution). Registration
  is only needed to actually play the classic app; it's not required for the
  Windows-zip data-only path above.

## 2. Locate your data files

EV Nova data lives in the game's `Nova Files` folder as classic-Mac
**resource-fork** files, or as cross-platform **`.ndat`** files (same bytes, in
the data fork). Windows uses **`.rez`** — and the unzipped Windows folder
needs no extraction step at all; it's plain files on disk, ready to copy in
as-is.

Copy your data into:

```
data/base/          ← your EV Nova base data (*.ndat or resource-fork files)
data/plugins/       ← plug-ins / total conversions
```

Both folders are git-ignored — nothing here is ever committed.

## 3. Extracting a resource fork on modern macOS

*Skip this section if you took the Windows-zip path above — `.rez` files need
no extraction, they're already plain files.*

Modern macOS can't use the old resource-fork APIs directly, but you have options:

- **This project's tool:** `novaswift-extract` (`Sources/novaswift-extract`,
  `swift run novaswift-extract`) reads resource-fork, `.ndat` and `.rez` files.
- Read a file's resource fork by appending `/..namedfork/rsrc` to its path.
- **ResForge** (<https://github.com/andrews05/ResForge>) — modern Swift editor
  with full EV Nova templates; good for inspecting/exporting by hand.
- **`.ndat` is the easy path** — it's the resource fork stored in a normal file,
  no fork trickery needed.

## 4. Free community plug-ins & total conversions (for testing and play)

These are **fan-made and freely downloadable**, and double as real test data for
the parser. They still require the base game to *play*, but their files are valid
Nova resource forks you can parse immediately.

`scripts/fetch-plugins.sh` downloads a curated set into `data/plugins/`:

- Polycon EV, The Frozen Heart, Femme Fatale, EV Classic for Nova,
  EV Override for Nova — from <https://andrews05.github.io/evstuff/>.
- Larger archives (ARPIA2, Anathema, Colosseum, …) are catalogued at
  <https://download.escape-velocity.games/> and the Internet Archive
  "Escape Velocity Plugin Collection".

**Redistribution caveat:** you may freely *download and play* these; *bundling*
one inside a shipped app is a per-author permission question — check each mod's
readme.

## 5. Godot frontend (Linux, Windows, Steam Deck): the Data Setup wizard

The Godot build has no demo mode: until your data is imported, the **Data Setup** wizard is the only thing it shows (plus Quit
and Settings). It works like the Apple app's wizard and copies your files into NOVA Swift's own data folder
(Linux/Steam Deck `~/.local/share/NovaSwift/data`, Windows `%APPDATA%\NovaSwift\data`, macOS
`~/Library/Application Support/NovaSwift/data`), so your original files are never modified and updates never touch them.

What you can pick: the game folder (Windows/Community Edition install with `EV Nova.exe`, or a Mac install), its `Nova Files`
folder, single `.rez`/`.ndat` files, or the Windows build's `.zip` as it is (no unzipping needed). Music (`Nova Music.mp3`),
the original fonts, race movies and `EVNova.ini` come along, and a `Nova Plug-ins` folder next to the game is imported as
plug-ins. The wizard checks the data (readable containers, the ships/systems/planets/outfits/weapons tables, menu art),
shows the detected version, checks free disk space, and only replaces your previous data once the new copy validates.

**Steam Deck:** in Desktop Mode put the `.zip` or the game folder on the Deck (USB stick or SD card appear under
`/run/media/...`; a browser download lands in `~/Downloads`), return to Game Mode and choose *Browse…*: the in-app browser has
shortcuts for Home, Downloads and the SD card and is fully pad driven (A open, B up, Y use this folder, X cancel). Installs it
spots by itself are listed on the page. Change the data later in *Settings > Data & Advanced > Re-import / Change Game Data…*.
