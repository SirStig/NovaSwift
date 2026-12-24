# NOVA Swift

![NOVA Swift](docs/branding/logo-banner.png?v=brand2)

A reimplementation of Escape Velocity Nova (Ambrosia Software, 2002), written in Swift. It runs on
macOS, iPadOS, iOS and tvOS, with a Godot version for Linux, Steam Deck and Windows (beta).

It reads the game data from your own copy of EV Nova. No game data is included.

[Website](https://sirstig.github.io/NovaSwift/) ·
[Download](https://sirstig.github.io/NovaSwift/download.html) ·
[TestFlight](https://testflight.apple.com/join/Q7Nj7fGE) ·
[Releases](https://github.com/SirStig/NovaSwift/releases) ·
[Plug-ins](https://github.com/SirStig/NovaSwift-Plugins) ·
[Issues](https://github.com/SirStig/NovaSwift/issues)

## Fidelity

Gameplay is checked against the original Windows executable (EV Nova CE) and matches it by
default. Changes to the rules are opt-in. It is still a beta; if something plays differently,
[file a fidelity issue](https://github.com/SirStig/NovaSwift/issues/new/choose).

![Functions compared and matching, by part of the original](docs/branding/fidelity-summary.svg?v=fb690c58)

<details>
<summary>Features beyond the original, and parts not needed</summary>

![NovaSwift's own features](docs/branding/features-summary.svg?v=7dd90621)

![Parts of the original NovaSwift doesn't need](docs/branding/not-needed-summary.svg?v=0f518ead)

</details>

## Building

On a Mac with Xcode:

```bash
git clone https://github.com/SirStig/NovaSwift.git
cd NovaSwift
scripts/setup.sh              # reference code
# copy your EV Nova data into data/base/ (see docs/players/GET_THE_DATA.md)
swift build && swift test
open app/NovaSwift.xcodeproj
```

For Linux and Windows see [godot/README.md](godot/README.md).

## Documentation

See [docs/](docs/README.md). Start with [Contributing](docs/development/CONTRIBUTING.md).

## Legal

EV Nova and its data belong to their owners and are not redistributed here. You need your own
copy. The plug-in catalog links to public downloads and rehosts only where the author's readme
allows it. No decompiled code is included. This is a fan preservation project, not affiliated with
Ambrosia Software, ATMOS or the original authors. Code licence: [LICENSE](LICENSE).
