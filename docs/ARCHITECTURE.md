# Architecture

How the port is put together. The Apple app and the Godot frontend are two hosts for the same Swift packages.

## Target

A native app on iOS, iPadOS, macOS and tvOS, plus a Godot 4 frontend for Linux, Steam Deck and Windows. The player supplies their own EV Nova data. Touch on iPhone and iPad. Keyboard, mouse and a controller on Mac and on the desktop build.

## Why a Swift engine

The simulation is written here, in Swift. Two existing codebases were read and left as references:

| Option | Verdict |
|---|---|
| Fork Kestrel (C++20, MIT, Metal renderer) | macOS desktop only, no iOS host, dormant since 2023, and its content is Lua rather than Nova plug-in data. |
| NovaJS in WKWebView | The field layouts are a useful reference. A web view is a poor fit for iOS input, audio and the App Store. |
| Swift, with SpriteKit on Apple and Godot on the desktop | What this repo is. One simulation. Two programs that draw it. |

`NovaSwiftEngine` steps a `World`. The frontend reads that state and draws it. SpriteKit and Godot stay in the frontends.

## Packages

`Package.swift` is the list. Dependencies are [ZIPFoundation](https://github.com/weichsel/ZIPFoundation) on Apple and Linux, and [swift-crypto](https://github.com/apple/swift-crypto). The Windows server extracts zips with `tar.exe`. ZIPFoundation is limited to Apple and Linux in the package manifest.

| Target | Role |
|---|---|
| `NovaSwiftKit` | Resource forks, `.ndat`, `.rez`, typed decoders, sprites, PICT, sound. |
| `NovaSwiftEngine` | Flight, combat, AI, spawning. Depends on Kit. |
| `NovaSwiftStory` | Missions, crön, NCB, pilots, economy. Depends on Kit and Engine. |
| `NovaSwiftNet` | Transports and the session wire format. No engine dependency. |
| `CENet` | Vendored ENet 1.3.18. Its own target so Game Center and Multipeer builds link it only when they import `NovaSwiftENet`. |
| `NovaSwiftENet` | ENet client, host and LAN discovery. Depends on Net, CENet and Crypto. |
| `NovaSwiftSync` | Maps `World` and `ControlIntent` onto the wire. Depends on Engine and Net. Sync is the package that imports both. |
| `NovaSwiftPluginStore` | Catalog, download and install. Depends on Kit, ZIPFoundation (Apple and Linux) and Crypto. |
| `NovaSwiftHD` | HD sprites and 3D model baking for the Apple app. Depends on Kit. |
| `NovaSwiftServerCore` | Dedicated server without `main`, so tests can drive it. |
| `NovaSwiftServer` | The `novaswift-server` executable. |
| `novaswift-extract` | CLI inspector. `swift run novaswift-extract`. Source is `Sources/novaswift-extract`. |
| `novaswift-hd` | CLI for HD packs. `swift run novaswift-hd`. |

The Apple UI is the Xcode project `app/NovaSwift/`. The desktop UI is `godot/`, with the SwiftGodot bridge in `godot/bridge/` (its own package).

## Data flow

`data/base/` and `data/plugins/` are git-ignored. NovaSwiftKit loads them. Plug-ins override by resource type and id. Both frontends build sprites from that resolved set, then call the same `World.step`.

`scripts/setup.sh` clones reference code into `third_party/`. That directory is git-ignored. The Swift decoders are a separate implementation, checked against:

- ResForge, for resource-fork, Rez, PICT and `snd` layouts
- Graphite, for `rlëD` and QuickDraw
- NovaJS (`novaparse`), for resource field layouts
- [evnova-utils](https://github.com/vasi/evnova-utils), for Perl field checks

## Rendering

On Apple, SpriteKit draws the scene, the HUD and the starfield from engine state. On the desktop, Godot does that job. The Godot design notes are in [GODOT_LAYER.md](GODOT_LAYER.md).
