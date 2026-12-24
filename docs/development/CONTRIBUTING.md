# Contributing

## Rules

- Match the original. The reference is the EV Nova CE executable
  ([engine rules](../reverse-engineering/ENGINE_RULES.md)). Anything that changes the rules of
  the game is an Enhancement in Settings, off by default.
- No game data in the repository: no sprites, sounds, text or resource files.
- No hardcoded names, prices or sample values in the play loop. Everything comes from the
  player's data.
- A feature the running game never calls is not done.
- No decompiled code. Describe behaviour in prose, formulas and addresses.

Plug-ins go to [NovaSwift-Plugins](https://github.com/SirStig/NovaSwift-Plugins).

## Building

The Apple app needs a Mac with Xcode. For Linux and Windows see the
[Godot README](../../godot/README.md).

```bash
scripts/setup.sh              # reference code into third_party/
# copy your game data into data/base/
swift build && swift test
open app/NovaSwift.xcodeproj
```

`scripts/run-two.sh` starts two copies on one Mac to test multiplayer.

## Layout

| Path | Contents |
|---|---|
| `Sources/NovaSwiftKit` | Resource forks, `.ndat`, `.rez`, decoders, sprites, sound, plug-in editing |
| `Sources/NovaSwiftEngine` | Flight, combat, AI, spawning. `World.step` |
| `Sources/NovaSwiftStory` | Missions, crön, control bits, pilots, economy |
| `Sources/NovaSwiftNet` | Transports and the wire format |
| `Sources/NovaSwiftSync` | Maps the world onto the wire |
| `Sources/NovaSwiftENet`, `CENet` | ENet client, host, LAN discovery |
| `Sources/NovaSwiftHD` | HD sprites and 3D models (Apple) |
| `Sources/NovaSwiftPluginStore` | Plug-in catalog, download, install |
| `Sources/NovaSwiftServer`, `NovaSwiftServerCore` | Dedicated server |
| `Sources/novaswift-extract`, `novaswift-hd` | Command-line tools |
| `app/NovaSwift` | SwiftUI and SpriteKit app, including the Plug-in Editor (macOS) |
| `godot` | Godot frontend and SwiftGodot bridge |

Both frontends run the same simulation. They read `World` and draw it. Plug-ins override base
resources by type and id.

## iCloud

The app uses the CloudKit container `iCloud.com.houseofkac.novaswift`: the private database for
game data sync (`GameDataCloudSync.swift`, record `GameDataArchive`), the public one for the
multiplayer lobby list. New record types must be promoted to Production in the CloudKit
Dashboard before a release build can use them.
