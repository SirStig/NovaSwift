# Multiplayer

Each player keeps their own galaxy and pilot. Players in the same star system are synced; players
apart only share presence. No save is ever merged.

## Model

- **Presence** (all players, low rate): id, name, system, ship. Sent on system change plus a
  heartbeat.
- **System sync** (players in one system): the smallest player id is that system's authority and
  runs NPCs, combat and events. Clients send input at about 30 Hz (unreliable), predict their own
  ship, and mirror the authority's world from snapshots at about 20 Hz. Handshake, events, chat,
  trade and story bits are reliable.
- A client's own ship health is taken from the snapshot; its position is predicted and blended
  back. Shots in snapshots are visual only, and a client skips its own.
- When the authority leaves, the next smallest id takes over and rebuilds the world, so NPCs
  re-roll.
- **Rules** (`SessionRules`, set by the host): PvP, real PvP damage, friendly fire, real death,
  trade, game speed. Presets `.safe` and `.fullStakes`. `carryEncounter` is declared but unused.
- **Story:** the shared world follows the authority. Outfitter, shipyard, escorts, salary and
  ranks use each player's own save. Control bits set during shared play are added to each
  participant's save; bits are never cleared and older progress is not copied.
- **Trade:** both sides confirm, any change resets confirmation, and each applies the swap to its
  own save. Mission cargo cannot be offered.

Lockstep is not used: it is fragile across join-in-progress and handoff, and the loop uses a
variable `dt`.

## Code

| Path | Role |
|---|---|
| `Sources/NovaSwiftNet` | `Transport`, `Messages`, `NetSession`, `SessionRules`, `PluginManifest`, `TradeCoordinator`, `CrossPlay` |
| `Sources/NovaSwiftSync` | `SystemSyncCoordinator`, `SystemSyncDriver` |
| `Sources/NovaSwiftENet` | ENet client and host, LAN discovery, directory client |
| `app/NovaSwift/Multiplayer` | Apple UI |
| `godot/net`, `godot/screens/multiplayer`, `godot/bridge/.../Net.swift` | Godot UI and bridge |

## Apple transports

Game Center (`GKMatch`) for internet play, MultipeerConnectivity for local Wi-Fi, and ENet for
cross-play. Game Center cannot list open matches, so the public lobby list is in the CloudKit
public database (container `iCloud.com.houseofkac.novaswift`). CloudKit only does discovery; the
host answers a join request with a Game Center invite.

| Record | Fields | Indexes |
|---|---|---|
| `Lobby` | `name`, `hostName`, `hostPlayerID` (String), `playerCount`, `maxPlayers`, `pluginCount`, `allowPvP`, `isOpen` (Int64), `pluginSignature` (String), `updatedAt` (Date) | `isOpen` queryable, `updatedAt` queryable and sortable |
| `JoinRequest` | `lobbyID`, `playerID`, `playerName`, `pluginSignature` (String), `createdAt` (Date) | `lobbyID` queryable, `createdAt` queryable and sortable |

Only a record's creator can write it. So a host cannot delete or reject a request (requests
expire), and `Lobby` record names are random UUIDs so they cannot be squatted.

Register `GKLocalPlayerListener` at authentication, or accepted invites never reach the app.
With auto-match there is no inviter, so both sides take the lowest `gamePlayerID` as host.

## Godot

Godot owns the sockets (ENet, LAN discovery, lobby UI); the Swift session and sync code is the
same as on Apple, fed through `ExternalTransport`. Use `MultiplayerPeer` with server relay. The
host is peer 1. A dedicated server calls `net_begin` and pumps but never creates a world.

The bridge API is `net_*` on `NovaWorld` (see `NovaWorld.swift`). Call `net_outgoing()` every
frame after `step`.

Not done: the Godot client has no auto-reconnect, and the authority does not yet send story bits.
In a session with others, menus do not pause the sim.

### Encryption

Optional DTLS, off by default, Godot only. The server's status reply carries the certificate.
The client pins its fingerprint per `host:port` on first use. A DTLS server cannot accept plain
clients, so Apple clients cannot join one.

### Plug-ins and versions

App versions do not have to match; the network protocol must. Plug-ins that change only
presentation are cosmetic and ignored. Others are compared by a hash of their gameplay resources
(`PluginGameplay.swift`). A mismatch is refused; if the server's set is in the catalog the client
offers to install and enable it, and restores your set afterwards.

### Tests

```
scripts/build-gdextension.sh
godot --headless --path godot -- --server --port 53999 --no-stdin &
NOVA_DATA_DIR=data/base godot --headless --path godot -s res://tests/net_e2e_client.gd -- A 53999 &
NOVA_DATA_DIR=data/base godot --headless --path godot -s res://tests/net_e2e_client.gd -- B 53999
```

`NOVASWIFT_GODOT_CLIENT=1 NOVASWIFT_HOST_PORT=53777 swift test --filter testHostForGodotClient`
hosts from Swift for a Godot client.

### Public server directory

Public servers are listed in
[`servers/servers.json`](https://github.com/SirStig/NovaSwift-Plugins/tree/main/servers). Add one
by pull request. The client downloads the file (cached up to 24 h) and status-queries each entry.

### Host a public server in 5 minutes

The [dedicated server](../players/DEDICATED_SERVER.md) is the recommended way. The older Godot
`--server` mode needs the game data on the machine:

```
scripts/run-dedicated-server.sh --name "My Server" --max-players 12 --rules safe --public
```

1. Open UDP 53735 (game) and 53736 (status, game port + 1). `--upnp` asks the router. Behind
   carrier-grade NAT, use a VPS or Tailscale.
2. `scripts/run-dedicated-server.sh --check` tests reachability.
3. `--public` prints a `servers.json` entry. Paste it into a fork of NovaSwift-Plugins, run
   `python3 servers/validate.py`, open a pull request.

Options are documented in `godot/net/server.cfg`.

### Hardening

See [Security](SECURITY.md).

### Cross-play with the Apple app

Apple and Godot players, and the dedicated server, share one ENet protocol. Two numbers in
`CrossPlayProtocol` must track the Godot side: `version` equals `NetProto.gd` `PROTO` (bump only
for wire-incompatible changes) and `appVersion` equals `project.godot` `config/version`.

Wire format:

1. UDP, ENet 1.3, IPv4 or IPv6, port 53735. Three channels, no compression, no checksum. ENet
   connect data is the client's peer id, a random 32-bit integer of at least 2. The server is
   peer 1.
2. Channel 0 is reliable. Channel 2 is unreliable (`UNSEQUENCED | UNRELIABLE_FRAGMENT`).
3. First byte is the kind: `0x01 HELLO`, `0x02 WELCOME`, `0x03 REJECT`, `0x04 PEER_JOIN`,
   `0x05 PEER_LEFT`, `0x06 KICK`, `0x07 PING`, `0x08 PONG`, `0x09 CHAT`, `0x0A REPORT`,
   `0x10 DATA`. Control packets are UTF-8 JSON.
4. Client sends `HELLO {proto:1, version, name, pw, manifest}`, `pw` being
   sha256hex("novaswift:" + password) or "". Server answers `WELCOME {your_id, server_name,
   host_name, has_local_player, rules, peers:[{id,name}], max, proto, version}` or
   `REJECT {code, message, detail}` with code `proto`, `password`, `full`, `plugins`, `banned` or
   `bad_request`. Timeouts: 10 s connect, 8 s handshake, 20 s silence. `PING {t, rtt}` every 2 s,
   unreliable.
5. `manifest` is `{plugins:[{id,name,contentHash}], signature, count}`, gameplay plug-ins only,
   compared as id and hash pairs.
6. `DATA` is `0x10`, int32 little-endian peer id, then `NetSession` bytes. To the server the id is
   the destination (-1 everyone else); from the server it is the source.
7. `KICK {reason}` precedes a disconnect.
8. Status query on game port + 1: `NSQ1`, version byte `0x02` (or `0x01`), zero padding to 1200
   bytes. Reply: `NSB1` plus JSON `{name, players, max, ver, pw, port, rules, dedicated, proto,
   dtls, fp, cert, sig, pcount, tc, plugins, addons}`, at most 6 KiB. Ignore unknown fields.
   LAN hosts broadcast the same beacon to port 53736 every 2 s.

The Apple client does not support DTLS servers.
