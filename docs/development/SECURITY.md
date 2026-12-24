# Security

The server is a relay. It simulates nothing, so it cannot referee gameplay. It limits abuse of
the relay, and every receiver validates what it gets.

Code: `NovaSwiftNet/NetSecurity.swift`, `NetSession.swift`, `NovaSwiftENet/ENetHostTransport.swift`,
`NovaSwiftServerCore/`, `godot/net/`.

## Status query (UDP amplification)

- A request of 512 to 2048 bytes (clients send 1200) is answered with at most
  `min(request, 1200)` bytes; larger JSON is trimmed and marked `truncated`. The protocol is
  described in [Multiplayer](MULTIPLAYER.md).
- A bare 4-byte `NSQ1` from old builds gets a tiny upgrade notice (1 per IP per 5 s, 20/s total).
- Anything else is dropped. Per IP: burst 5, 2/s; at most 4096 sources tracked.

## Connection limits

- 128 KiB max packet, 2 MiB waiting data, 8 connections per address (configurable).
- 8 s handshake, 20 s idle. Only `HELLO` and `PING` before the handshake.
- 300 packets/s (burst 600) and 512 KiB/s (burst 1 MiB). Size caps: `HELLO` 32 KiB, `DATA`
  64 KiB, `CHAT`/`PING`/`REPORT` 1 KiB.
- 50 violation points in 30 s kick. 3 kicks in 10 minutes, or 10 failed handshakes in a minute,
  block the address for 10 minutes (never 127.0.0.1).

## Validation

Every wire field is length and range capped; bad data is dropped. The relay rewrites sender
identity. Host-only messages are accepted only from the host, snapshots only from the system
authority, story bits only from that authority and in range. Names are stripped of control, bidi
and zero-width characters, limited to 24 characters, and reserved look-alikes are refused. Chat is
limited to 200 characters and 2/s.

## Admin panel

- Binds 127.0.0.1 unless you opt in. No built-in TLS: use an SSH tunnel or a TLS proxy (set
  `X-Forwarded-Proto: https` and `NOVASWIFT_ADMIN_HOSTS`).
- `HttpOnly; SameSite=Strict` cookie, 12 h sessions. Writes need the `X-NS-Admin` header and a
  same-origin `Origin`; `Host` is checked.
- Lockout after 5 wrong passwords, doubling up to 1 h.
- Actions go to `logs/audit.log`, without secrets.

## Plug-in downloads by the server

HTTPS only, 800 MB cap, checksum verified when the catalog has one. No absolute paths, `..` or
symlinks; at most 10 000 entries and 3 GB unpacked. Nothing downloaded is executed.

## Self-update

The server only installs assets from
`github.com/SirStig/NovaSwift/releases/download/server-v<ver>/` with a valid `server-update.json`
and `.sig` (RSA-4096, the same key as game updates, `godot/updater/update_pubkey.pem`), a newer
version and a matching size and SHA-256. See [Releasing](RELEASING.md) for signing.

## Service sandbox

`packaging/server/install-server.sh` writes a hardened systemd unit: program files root-owned,
only `data/` writable by the `novaswiftd` account. The Docker image runs as UID 10001,
read-only, with no capabilities.

## Known limits

- The system authority is a player. A modified client can lie within the plausible range: place
  NPCs, report hits, set in-range story bits. Use `safe` rules or a server you trust.
- Game traffic is not encrypted except with Godot DTLS. The password travels as a hash.
- ENet's handshake is not spoof-proof; rely on your provider for volumetric DDoS.
- Users behind one NAT address share limits and mutes.
