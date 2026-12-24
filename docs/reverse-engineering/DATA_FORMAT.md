# Data formats

Type codes are four Mac Roman bytes (`shïp`, `wëap`, `oütf`, `mïsn`, `spöb`, `sÿst`, ...).
Compare raw bytes, not UTF-8. Resource ids are signed 16-bit and start at 128.

## 1. Resource types

| Code | Holds |
|---|---|
| `shïp`, `wëap`, `oütf` | Ships, weapons, outfits |
| `spöb`, `sÿst`, `gövt` | Stellars, systems, governments |
| `düde`, `flët`, `përs` | AI archetypes, fleets, named captains |
| `mïsn`, `crön`, `ränk`, `jünk`, `öops` | Missions, events, ranks, junk, disasters |
| `spïn`, `shän`, `rlëD`, `rlë8`, `bööm` | Sprite descriptors, ship animation, sprite sheets, explosions |
| `dësc`, `STR#`, `ïntf`, `cölr` | Text, string lists, status bar, colours |
| `PICT`, `snd `, `cicn`, `vers` | Standard Mac types |

Load order is base data, then plug-ins. A plug-in resource with the same type and id replaces
the base one. `.ndat` is used by Mac and cross-platform files, `.rez` by Windows.

## 2. Container / file format

### 2.1 Macintosh resource fork

On classic Mac OS, Nova data files and plug-ins store everything in the **resource fork**
(the data fork is empty). Big-endian throughout. Layout:

**Header — 16 bytes at offset 0:**

| Offset | Size | Field |
|--------|------|-------|
| 0 | u4 | Offset to resource **data** section |
| 4 | u4 | Offset to resource **map** |
| 8 | u4 | Length of data section |
| 12 | u4 | Length of map |

**Resource data section:** a sequence of resources; each is `u4 length` followed by `length`
bytes of raw resource data. A resource's data is located by adding its 3-byte data offset
(from the reference list) to the header's data-section offset.

**Resource map:**

| Offset | Size | Field |
|--------|------|-------|
| 0 | 16 bytes | (copy of the file header — usually ignored) |
| 16 | u4 | reserved (next-map handle) |
| 20 | u2 | reserved (file ref) |
| 22 | u2 | resource-fork attributes |
| 24 | u2 | offset to **type list**, from start of map |
| 26 | u2 | offset to **name list**, from start of map |

**Type list** (at map + typeListOffset):
- `u2 numTypes - 1` (count is stored minus one)
- then one 8-byte entry per type:
  - `4 bytes` type code (raw Mac Roman, e.g. `shïp`)
  - `u2` number of resources of this type **minus one**
  - `u2` offset to this type's **reference list**, measured **from the start of the type list**

**Reference list** (one contiguous run per type, in type-list order): 12 bytes per resource:
- `s2` resource ID
- `u2` offset to resource name (from start of name list), or `0xFFFF` if unnamed
- `u1` resource attributes
- `u3` (3-byte, big-endian) offset to this resource's data, from start of data section
- `u4` reserved (handle)

**Name list** (at map + nameListOffset): Pascal strings (1 length byte + bytes).

### 2.2 `.ndat`

`.ndat` is **exactly the resource-fork bytes stored in the data fork** of an ordinary file (no
Mac fork needed). Parse it with the identical layout from §2.1 — just read the whole file as the
"resource fork" byte stream. Ambrosia migrated the Mac base data to `.ndat` so the same files
work on macOS, Windows, and Linux.

### 2.3 `.rez` — the "BRGR" Rez format (VERIFIED against real files)

`.rez` files are the Graphite "Rez" format, magic `BRGR` (0x42524752), not the old MacBinary
container.

Byte layout (per ResForge `RezFormat.swift` / burgerlib `brrezfile.cpp`) — **little-endian except
where noted**:

```
Root header (12 bytes)
  u32  signature      "BRGR" (read BIG-endian; == 0x42524752)
  u32  numGroups      == 1
  u32  headerLength    (<= file size)
Group header (12 bytes)
  u32  groupType      == 1
  u32  baseIndex       (resource indices are offset by this)
  u32  numEntries       N (last entry is the resource map itself)
Entry table: numEntries × 12 bytes
  u32  dataOffset       (absolute offset of this resource's raw bytes)
  u32  dataSize
  u32  nameOffset       (skipped — map is assumed the last entry)
Resource map (at offsets[last]) — read BIG-endian:
  u32  typeListOffset   (relative to mapOffset)
  u32  numTypes
  Type list: numTypes × 12 bytes
    u32/4cc  type          (raw Mac Roman four-char code, e.g. shïp)
    u32      resListOffset  (relative to mapOffset)
    u32      numResources
  Resource list: numResources × (10 + 256) bytes each
    u32   index         (subtract baseIndex → row in the entry table)
    u32   type          (duplicate; skip)
    i16   id
    char  name[256]     (NUL-terminated Mac Roman C string, fixed 256-byte field)
  → raw data at entryTable[index].dataOffset, length entryTable[index].dataSize
```

Note: resource IDs are `Int16` (signed), so negative IDs are possible. Data bytes are stored raw
(no per-resource length prefix — unlike the classic fork, whose data section prefixes each blob
with a u32 length).

## 3. Sprites

A `spïn` resource names a sprite sheet and its grid (tile size, columns, rows). The pixels are
in `rlëD`, `rlë8` or `PICT`. PICT sprites use a separate mask PICT.

### 3.2 `rlëD` (16-bit) / `rlë8` (8-bit) RLE format

`rlë8` = 8-bit palette-indexed; `rlëD` = 16-bit direct color ("D" for deep). Nova ships `rlëD`.
Structure below is from the NovaJS reference decoder
(https://github.com/mattsoulanille/NovaJS, `novaparse/.../RledResource.ts`). Big-endian.

**Header:**

| Offset | Size | Field |
|--------|------|-------|
| 0 | u2 | frame width (px) |
| 2 | u2 | frame height (px) |
| 4 | u2 | bit depth (16 for `rlëD`) |
| 6 | u2 | (reserved / palette-related) **(unverified)** |
| 8 | u2 | number of frames |
| ...| | (remaining header bytes reserved) |

**Frame data** follows as a stream of **32-bit tokens**: the **high byte is the opcode**, the low
24 bits are a **count/length**:

| Opcode | Name | Meaning |
|--------|------|---------|
| `0x00` | End of frame | Frame finished; advance to next frame |
| `0x01` | Line start | Begin a new scanline; reset the x cursor to 0 |
| `0x02` | Pixel data | Count = number of **bytes** of literal pixel data that follow inline; copy them, then **pad to a 4-byte boundary** |
| `0x03` | Transparent run | Skip `count` bytes' worth of pixels (leave transparent); for 16-bit, pixels = count/2 |
| `0x04` | Pixel run | Repeat a single pixel value across `count`'s worth of pixels |

Decoding walks scanline by scanline: `Line start` resets x, then a mix of transparent/pixel/run
tokens fills the row until the next `Line start`; `End of frame` closes the frame. Repeat for
`frameCount` frames, each `width×height`.

**Pixel color (`rlëD`, 16-bit):** each pixel is a big-endian u2 in **x1-5-5-5** layout
(classic Mac 16-bit, a.k.a. `xRGB1555` / ARGB1555):
- bit 15: unused (treat alpha as opaque)
- bits 14-10: red (5 bits)
- bits 9-5: green (5 bits)
- bits 4-0: blue (5 bits)

Upscale 5→8 bits by `(v << 3) | (v >> 2)`. Transparency comes from the transparent-run opcodes,
not from a color key.

`rlë8` uses the same tokens with 1-byte palette indices.
