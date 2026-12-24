# Packaging and releases

Releases are built and published by hand. The GitHub workflow is not used. Packages never contain
EV Nova data.

## Desktop (Godot)

Needs Godot 4.7.2 with export templates. Use `--export-release`; debug templates are not used.

| Platform | Command | Built on |
|---|---|---|
| macOS arm64 | `scripts/package-macos.sh` | Mac. Ad-hoc signed, not notarised |
| Linux x86_64, Steam Deck | `scripts/package-linux.sh` | Linux |
| Windows x86_64 | `scripts\package-windows.ps1 -Godot <godot.exe>` | Windows with the Swift toolchain |

Output goes to `godot/export/`.

- Linux links the Swift runtime dynamically with an `$ORIGIN` rpath. Do not use
  `-static-stdlib`: the bridge and SwiftGodot would each embed a runtime. The glibc ceiling is
  2.38 (SteamOS 3). `package-linux-docker.sh` builds against 2.35.
- Windows users need the VC++ redistributable.
- `scripts/build-mini-ffmpeg.sh` builds the bundled decode-only FFmpeg (7.1.1, LGPL, shipped with
  `FFMPEG-LICENSE.txt`) used for original movies. Packaging scripts call it. On Windows it needs
  Docker Desktop.
- Optional smaller Godot templates: `scripts/build-godot-template.sh`.

Layouts the updater requires: Linux `NovaSwift.sh`, `NovaSwift.x86_64`, `NovaSwift.pck`;
Windows `NovaSwift.exe`, `NovaSwift.pck`; at the top or in one wrapper folder. Build tars on
Linux or with `COPYFILE_DISABLE=1`.

The Apple app is archived from Xcode. Game data sync and lobbies need their CloudKit schema
promoted to Production.

## Release steps

Once: `scripts/release-sign.sh --init` creates the key at
`~/.config/novaswift/update_signing_key.pem` and the public key in `godot/updater/`. Commit the
public key. Back up the private key; if it is lost, players must update by hand once.

For each release:

1. Set `config/version` in `godot/project.godot` (and `CrossPlayProtocol.appVersion`), commit,
   tag `vX.Y.Z`.
2. Build the packages.
3. Sign:
   ```
   scripts/release-sign.sh --version X.Y.Z \
     --asset linux-x86_64=godot/export/NovaSwift-linux-x86_64.tar.gz \
     --asset windows-x86_64=godot/export/NovaSwift-windows-x86_64.zip
   ```
4. Create the GitHub release with the archives, `update.json` and `update.json.sig`. Without the
   last two, the updater ignores it.

A version with a suffix (`-beta.2`) or a pre-release flag is experimental; `--channel` overrides,
and the signed channel wins. To withdraw a release, unpublish it or publish a higher one.

Server releases: bump `ServerVersion.current`, run `scripts/package-server.sh`, then

```
scripts/release-sign.sh --server --version 0.2.0 --asset linux-x86_64=... --asset linux-arm64=... --asset macos-arm64=...
```

and attach everything to the release tagged `server-v0.2.0`.

## Auto-updater

Code in `godot/updater/`, test in `godot/tests/updater_selfcheck.gd`. Desktop Linux and Windows
only; on macOS, read-only installs, Flatpak, AppImage, Snap and Steam it opens the download page.

- Checks GitHub at most daily. Nothing downloads until the player chooses Update Now.
- HTTPS to allow-listed GitHub hosts, redirects re-checked.
- The manifest signature (RSA PKCS#1 v1.5, SHA-256) is verified before anything is read. The
  archive must match its name, size and SHA-256, and the version must match the tag and be newer.
  The only downgrade is an explicit return to stable.
- A copy of the game in `user://update/run/` swaps files, keeping the old ones in `.update_bak`
  and rolling back on failure. If interrupted, the next run rolls back, or copy the files back by
  hand. Pilots, settings and data live outside the install folder.

## Steam Deck install

1. In Desktop Mode extract the tarball, for example to `~/Games/NovaSwift/`.
2. Run it and import your data.
3. In Steam choose Add a Non-Steam Game and pick NOVA Swift or `NovaSwift.sh`.
4. Use the Gamepad controller template.

Settings and saves are in `~/.local/share/godot/app_userdata/NOVA Swift (Godot)/`.
