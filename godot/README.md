# Godot frontend

The Linux, Steam Deck and Windows version (it also runs on macOS). Godot handles the window,
input, audio and drawing. The simulation and story code are the same Swift packages as the Apple
app, loaded through a SwiftGodot GDExtension in `bridge/`.

## Build and run

Needs a Swift 6 toolchain and Godot 4.6 or later (developed on 4.7).

```
scripts/build-gdextension.sh          # builds the bridge into godot/bin/
godot --path godot                    # or open godot/project.godot
```

On first run, import your game data in the Data Setup wizard. In a checkout `data/base` is used
automatically, and `NOVA_DATA_DIR` overrides it.

Self-checks in `tests/` run headless:

```
godot --headless --path godot -s res://tests/<name>.gd
```

`scripts/plugins-check.sh` loads real plug-ins. Packaging is in
[RELEASING](../docs/development/RELEASING.md).

## Versions

SwiftGodot tracks `main`, locked by `bridge/Package.resolved`. The minimum Godot version in
`project.godot` and `NovaSwift.gdextension` must be at least the one SwiftGodot's bindings were
generated from, or the editor crashes. Change them together.

## Layout

| Path | Contents |
|---|---|
| `Main.gd` | Flight |
| `screens/` | Menus, spaceport, map, settings, multiplayer |
| `ui/classic/` | The original UI, built from the player's data |
| `ui/novaswift/` | The modern UI |
| `flight/`, `audio/`, `net/`, `updater/`, `debug/`, `editor/` | As named |
| `Prefs.gd` | Settings (`user://settings.cfg`) |
| `bridge/` | Swift side; `NovaWorld` is the node GDScript talks to |

## Classic UI kit

`ui/classic/` draws the original DLOG/DITL dialogs (`ClassicDialog.gd`), three-state buttons
(`ClassicButton.gd`), theme (`ClassicTheme.gd`) and the `ïntf` status bar (`AuthenticHUD.gd`).
Item indices are 0-based DITL indices. A screen checks `ClassicTheme.classic("dialogs")` and
builds the classic or modern version. Classic is the default.

```gdscript
var d = ClassicDialog.from_ditl(nova, 1011, {"frame_pict": 8531, "labels": {0: "Done"},
    "actions": {0: func(): done()}})
ClassicDialog.modal(layer, d, 0.55)
```

## Errors and crash reporting

`Boot.gd` loads the main scene and shows `ui/ErrorScreen.gd` if that fails. `ui/CrashLogger.gd`
and `ui/ErrorWatch.gd` capture script and engine errors at runtime. Players can export a report
from Settings.

## Rules for editing

People play from the live tree. Parse-check after editing GDScript. Do not use `:=` where the
type cannot be inferred.

## Real plug-in verification

`scripts/plugins-check.sh` runs the loader against downloaded plug-ins. Run it after changing
resource loading or plug-in merging.
