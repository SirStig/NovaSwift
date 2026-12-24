# Dedicated server

An always-on multiplayer server. It needs no game and no EV Nova data. It handles joining, relays
players, and enforces rules and moderation. Apple, Linux, Steam Deck and Windows players can share
it. Manage it in a browser at `http://localhost:53737`.

## Install

**Your own PC.** Download `NovaSwiftServer-<system>` from
[Releases](https://github.com/SirStig/NovaSwift/releases) (tags `server-v…`) and unpack it. Run
`Start Server.bat` (Windows), `Start Server.command` (macOS, first time right-click > Open) or
`./NovaSwiftServer` (Linux). It prints the admin password once and opens the setup wizard.

**Linux VPS or Raspberry Pi** (x86_64 or arm64):

```
curl -fsSL https://raw.githubusercontent.com/SirStig/NovaSwift/main/packaging/server/install-server.sh | sudo bash
ssh -L 53737:localhost:53737 you@server     # then open http://localhost:53737
```

Run it again to upgrade. Flags: `--version X.Y.Z`, `--admin-public`, `--no-firewall`,
`--uninstall`, `--allow-unsigned`, `--allow-downgrade`.

**Docker:**

```
cd packaging/server && docker compose up -d && docker compose logs novaswift | head -30
```

## Network

Open UDP 53735 (game) and 53736 (status) on your router or provider firewall. Keep TCP 53737
closed. The panel can try UPnP and warns about carrier-grade NAT; if you cannot forward ports, use
Tailscale or ZeroTier.

## Files

`server.cfg`, `plugins/`, `logs/` and `cache/` are kept beside the program if that folder is
writable, otherwise in the platform data folder. `--data DIR` or `NOVASWIFT_SERVER_DIR` overrides.
`server.cfg` is commented; restart after editing it by hand.

Options: `--port`, `--admin-port`, `--no-browser`, `--no-stdin`, `--reset-admin-password`,
`--quiet`, `--version`. Type `help` at the console for commands (kick, ban, mute, rules and so on).

## Plug-ins and public listing

Turn plug-ins on from the catalog in the panel. Gameplay plug-ins become required for players;
art and sound ones are optional. You can upload your own file, which players must install
themselves.

The Public listing page builds your `servers.json` entry and opens GitHub to submit it.

## Updates

The server checks for signed releases and can install them (`auto_update`). Under the Linux
installer a separate root service does the install; see
`journalctl -u novaswift-server-update`.

## Building

```
swift build -c release --product novaswift-server
scripts/package-server.sh
scripts/embed-server-web.py     # after editing Sources/NovaSwiftServerCore/Web
```
