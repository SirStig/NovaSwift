# HD sprites and 3D models

A pack replaces sprites with HD art or 3D models. It changes presentation only: frame layout,
size, hit masks and weapon exit points stay original. It is off by default (Settings > Graphics).
Anything missing or invalid draws the classic sprite and logs why. Plug-ins carrying a pack still
work in the original game.

## Targets

Art is keyed by sprite id (the `rlëD` or PICT sheet id). Find it from `shän` `BaseImage` for
hulls, or `spöb`/`röid`/`wëap`/`bööm` Graphic > `spïn` for others.

- `sprite`: a PNG atlas with the classic sheet's layout at `scale` times the size.
- `model`: a USDZ (also usd/usda/usdc, scn, dae, obj), Y up, nose +Z. It is rendered into the
  classic frames, so it only suits sheets that are headings. Explosions, animated stellars and the
  starfield must be `sprite`.

## Effects on models

Engine glow, running lights and weapon flash are rendered into the classic overlay sprites. Mark
glowing parts by name (`engine`, `thruster`, `exhaust`; `light`, `beacon`, `nav_`; `weapon`,
`muzzle`) or list emitters:

```
"effects": [{"layer": "engine", "at": [0.13, 0, -0.93], "radius": 0.09, "color": [0.65, 0.85, 1]}]
```

Positions are in fitted model space: centred, widest horizontal extent -1 to 1.

## Packaging

**In the plug-in file:** resource `NSgx` #<sprite id> holds the JSON descriptor, `NSbl` #<any>
the PNG or USDZ (`"blob": <id>`).

```
novaswift-hd embed "Plug.rez" "Art.nsx" "Plug HD.rez"
novaswift-hd unembed "Plug HD.rez" "Art.nsx"
```

**As a folder `<name>.nsx`** with `manifest.json`: inside a plug-in's folder or beside `Name.rez`
with the same name, it follows that plug-in. In a folder of its own it is a graphics-only plug-in.
Sidecars apply after in-file descriptors in load order; later wins.

```json
{
  "format": 1, "name": "My pack", "author": "…", "license": "MIT",
  "graphics": [
    { "kind": "model",  "sprite": 1010, "file": "starbridge.usdz" },
    { "kind": "model",  "sprite": 2002, "file": "world.usdz",
      "bake": { "yaw": 180, "pitch": 12, "atmosphere": [0.3, 0.75, 0.85] } },
    { "kind": "sprite", "sprite": 2300, "file": "station@4x.png", "scale": 4 }
  ]
}
```

## Descriptor fields

| Field | Meaning |
|---|---|
| `kind` | `sprite` or `model` |
| `sprite` | sprite id (sidecar only) |
| `file` / `blob` | sidecar path / `NSbl` id |
| `scale`, `columns`, `frameCount` | sprite atlas: pixels per classic pixel (2), frames per row (6), optional check |
| `overlays` | `keep` or `hide` classic overlays not replaced (models hide, sprites keep) |
| `live` | model may be drawn live in 3D |
| `layers` | effect layer to part-name substrings |
| `effects` | emitters: `layer`, `at`, `radius` (0.06), `color` |
| `shield` | hull shield bubble colour, used only without a classic shield layer |
| `bake.pitch` | camera elevation (38; 12 for planets) |
| `bake.yaw`, `tilt`, `rotate` | turn about Y; turn about X (±90 fixes Z-up); full `[x,y,z]` |
| `bake.orientation` | 3x3 row-major matrix, overrides the above |
| `bake.bankRoll`, `fit`, `scale` | bank angle (30), footprint fraction (1), detail cap |
| `bake.light`, `exposure`, `atmosphere` | key light, light multiplier, planet rim colour |

Models are lit to match the classic art (0.6x to 3x). Atlases are capped at 8192 px a side and
4 megapixels.

## Testing a pack

```
novaswift-hd preview <Nova Files> <plug-ins dir> <out>   # what the game would load, plus comparisons
scripts/hd-pack-check.sh <pack.nsx> [out]                # Godot: load, winding, light match
```

Other `novaswift-hd` commands: `model`, `planet`, `refsheet`, `orient`, `portrait`, `sheetinfo`,
`shields`, `probe`. The dev console's `hd` command shows what loaded.

For the plug-in catalog, tag the entry `HD Graphics`, set `minNovaSwiftVersion`, and list the
plug-in it draws for under `dependencies`.

## Code

`NovaSwiftKit/GraphicsEnhancements.swift` (descriptors and discovery), `Sources/NovaSwiftHD`
(baking and live 3D, Apple), `app/NovaSwift/Data/HDGraphics.swift`, `godot/flight/LiveHulls.gd`.
