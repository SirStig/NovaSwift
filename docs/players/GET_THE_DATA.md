# Getting the game data

NovaSwift does not include EV Nova. You need your own copy. Owning it is fine; redistributing
its data files is not.

## Get the files

EV Nova is no longer sold. The easiest source is the Windows build's `.zip` from
<https://andrews05.github.io/evstuff/>. Its `.rez` files work as they are; nothing needs
installing or registering.

To run the classic game too, the community "EV Nova mod 4" build runs on current macOS. Owners
can generate a registration code with Decoder Ring (released 2023 by Andrew Welch).

Data lives in the `Nova Files` folder as `.rez` (Windows), `.ndat` or classic Mac resource-fork
files.

## Import on Apple devices

The Data Setup wizard asks for your game folder on first launch. After that it can sync the data
through your own private iCloud to your other devices.

Apple TV has no file browser. It restores from iCloud if it can. Otherwise the wizard shows an
address (`http://<tv-ip>:8017`); open it in a browser on the same network and drop your
`Nova Files` folder on the page. A game controller is required on Apple TV.

## Import on Linux, Steam Deck and Windows

The Data Setup wizard accepts the game folder, its `Nova Files` folder, single `.rez`/`.ndat`
files, or the Windows `.zip` without unzipping. It copies them into NovaSwift's own folder and
leaves the originals alone:

| Platform | Folder |
|---|---|
| Linux / Steam Deck | `~/.local/share/NovaSwift/data` |
| Windows | `%APPDATA%\NovaSwift\data` |
| macOS | `~/Library/Application Support/NovaSwift/data` |

Music, fonts, movies and a `Nova Plug-ins` folder next to the game are imported too. To change
the data later: Settings > Data & Advanced.

On Steam Deck, copy the zip over in Desktop Mode (`~/Downloads` or an SD card), then choose
Browse in the wizard.

## From a source checkout

Put the base data in `data/base/` and plug-ins in `data/plugins/`. Both are git-ignored.
`scripts/fetch-plugins.sh` downloads some free plug-ins for testing.

A resource fork can be read by appending `/..namedfork/rsrc` to the path.
`swift run novaswift-extract` reads all three formats.
