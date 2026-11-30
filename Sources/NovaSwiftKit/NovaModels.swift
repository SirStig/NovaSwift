import Foundation

// Typed decoders for EV Nova resource *bodies*. Field offsets are the on-disk
// byte layout (big-endian), cross-checked against NovaJS `novaparse` and the
// EV Nova Bible. All multi-byte fields are big-endian (classic Mac / QuickDraw).

// MARK: Little byte helpers (big-endian, bounds-safe)

@inline(__always) private func i16(_ d: Data, _ off: Int) -> Int {
    guard off >= 0, off + 2 <= d.count else { return 0 }
    let base = d.startIndex + off
    let v = (Int(d[base]) << 8) | Int(d[base + 1])
    return v >= 0x8000 ? v - 0x10000 : v
}

@inline(__always) private func u16(_ d: Data, _ off: Int) -> Int {
    guard off >= 0, off + 2 <= d.count else { return 0 }
    let base = d.startIndex + off
    return (Int(d[base]) << 8) | Int(d[base + 1])
}

@inline(__always) private func u32(_ d: Data, _ off: Int) -> UInt32 {
    guard off >= 0, off + 4 <= d.count else { return 0 }
    let b = d.startIndex + off
    return (UInt32(d[b]) << 24) | (UInt32(d[b + 1]) << 16) | (UInt32(d[b + 2]) << 8) | UInt32(d[b + 3])
}

/// A signed 32-bit big-endian field (ResForge's `DLNG` template type).
@inline(__always) private func i32(_ d: Data, _ off: Int) -> Int {
    Int(Int32(bitPattern: u32(d, off)))
}

/// A single 64-bit big-endian flag field (`Contribute`/`Require` — ResForge's
/// `QB64` template type reads them as one 8-byte value, not two Int32s).
@inline(__always) private func u64(_ d: Data, _ off: Int) -> UInt64 {
    guard off >= 0, off + 8 <= d.count else { return 0 }
    let b = d.startIndex + off
    var v: UInt64 = 0
    for i in 0..<8 { v = (v << 8) | UInt64(d[b + i]) }
    return v
}

/// Read a NUL-terminated Mac Roman C-string from a fixed-size field at `off`,
/// reading at most `maxLen` bytes. Trailing garbage after the NUL is ignored.
@inline(__always) private func cstr(_ d: Data, _ off: Int, _ maxLen: Int) -> String {
    guard off >= 0, off < d.count else { return "" }
    let start = d.startIndex + off
    let end = min(start + maxLen, d.endIndex)
    var bytes: [UInt8] = []
    var i = start
    while i < end {
        let b = d[i]
        if b == 0 { break }
        bytes.append(b)
        i += 1
    }
    return String(macRoman: bytes)
}

// MARK: spïn — sprite descriptor (which rlëD, and its tile grid)

public struct SpinRes {
    public let id: Int
    public let spriteID: Int   // → rlëD / rlë8 resource id
    public let maskID: Int
    public let tileWidth: Int
    public let tileHeight: Int
    public let tilesAcross: Int
    public let tilesDown: Int

    public init(_ r: Resource) {
        id = r.id
        let d = r.data
        spriteID = i16(d, 0)
        maskID = i16(d, 2)
        tileWidth = i16(d, 4)
        tileHeight = i16(d, 6)
        tilesAcross = i16(d, 8)
        tilesDown = i16(d, 10)
    }
}

// MARK: shän — ship animation (base hull + engine glow/light/weapon overlay
// layers, and real per-hull weapon exit points). Full 192-byte layout verified
// byte-for-byte against ResForge's Shan Editor (`ShanWindowController.load()`,
// third_party/ResForge/Plugins/Sources/NovaTools/Shan Editor/) and cross-checked
// against real base-game data (e.g. shän #131 "Leviathan": engine layer 1406/
// 1407/180×180 distinct from the 1006/1007/144×144 base layer; beamPoints show
// a genuine symmetric (±20, 40) dual-turret mount pair).

/// One weapon exit point on a hull, in the ship's own sprite-space coordinates
/// (origin at the hull's centre; +y is "up" in the unrotated sprite, i.e. the
/// nose direction). `z` is QuickDraw draw-order depth (front/behind the hull),
/// not a third spatial axis.
public struct ShanExitPoint {
    public let x: Int
    public let y: Int
    public let z: Int
}

public struct ShanRes {
    public let id: Int
    public let baseSpriteID: Int   // → rlëD id directly (spïn indirection is a fallback; see NovaGame.shipSpriteData)
    /// Mask PICT ids for each layer, used only when the layer's sprite id has
    /// no `rlëD` and is drawn from a PICT sheet instead (@2/@14/@24/@32/@40/@66).
    public let baseMaskID: Int
    public let altMaskID: Int
    public let engineMaskID: Int
    public let lightMaskID: Int
    public let weaponGlowMaskID: Int
    public let shieldMaskID: Int
    public let baseSetCount: Int   // number of animation *sets* (banking/lit variants), NOT headings; hulls rotate through 36 headings
    public let baseWidth: Int
    public let baseHeight: Int
    /// The ship's own authored engine-glow overlay sprite (→ rlëD id), drawn
    /// centred on the hull and additively blended — real per-hull thruster
    /// art, not a synthesized effect. <= 0 means this hull has none (rare;
    /// most warship/freighter hulls do).
    public let engineSpriteID: Int
    public let engineWidth: Int
    public let engineHeight: Int
    /// Running-lights overlay (→ rlëD id), the blinking hull lights layer.
    /// <= 0 means none. Fields @30/@34/@36 (spriteID/width/height).
    public let lightSpriteID: Int
    public let lightWidth: Int
    public let lightHeight: Int
    /// Weapon-glow overlay (→ rlëD id), flashed when the hull fires. <= 0 means
    /// none. Fields @38/@42/@44.
    public let weaponGlowSpriteID: Int
    public let weaponGlowWidth: Int
    public let weaponGlowHeight: Int
    /// Shield-bubble overlay (→ rlëD id), drawn over the hull and flared when
    /// the ship's shields absorb a hit — the layer the "Shields" graphics
    /// plug-in populates (base-game hulls leave it at -1). <= 0 means none.
    /// Fields @64/@68/@70 (spriteID/width/height); mask @66 is unused by us.
    public let shieldSpriteID: Int
    public let shieldWidth: Int
    public let shieldHeight: Int
    /// Alternating-sprite overlay (→ rlëD id). Bible: "Sprites from the alt
    /// sprite sets can be displayed on top of the basic sprite for the ship,
    /// cycling through each available set." The layer stock hulls leave unset
    /// (-1) and plug-ins use for pulsing/rotating hull detail. Fields
    /// @12/@16/@18/@20 (spriteID / setCount / width / height); mask @14 unused.
    public let altSpriteID: Int
    /// How many alternating sets the alt sheet packs (Bible `AltSetCount`). The
    /// overlay cycles through them at `animDelay`, same cadence as the base
    /// sheet's `.animation` extra frames.
    public let altSetCount: Int
    public let altWidth: Int
    public let altHeight: Int
    /// `BaseTransp` (@10): "The inherent transparency of the basic sprite images,
    /// from 0 (no transparency) to 32 (fully transparent)" (Bible). Clamped to
    /// 0...32 on decode; see `baseOpacity` for the renderer-ready form.
    public let baseTransparency: Int

    /// `baseTransparency` as a 0...1 alpha multiplier for the hull sprite —
    /// 0 transparency → fully opaque, 32 → fully invisible.
    public var baseOpacity: Double { 1.0 - Double(baseTransparency) / 32.0 }
    /// Whether this hull carries a usable alternating-sprite overlay.
    public var hasAltLayer: Bool { altSpriteID > 0 && altSetCount > 0 }
    /// Number of sprite frames in ONE full rotation (Bible "FramesPer", @52).
    /// Usually 36 (10°/frame); big hulls use more (e.g. 64) for smoother turns.
    /// The base sheet packs `baseSetCount` such sets back-to-back, so frame
    /// `set*framesPerSet + heading` selects a given set's heading.
    public let framesPerSet: Int
    /// The base-image "extra frames" flags (@46). See `ExtraFrames`; the first
    /// four uses (banking/folding/keyCarried/animation) are mutually exclusive.
    public let extraFrameFlags: Int
    /// Frame-advance delay for animated/folding parts, in 1/30 s (Bible AnimDelay, @48).
    public let animDelay: Int
    /// Weapon-glow fade-out rate (Bible WeapDecay, @50); lower = slower decay.
    public let weapDecay: Int
    /// Running-light blink behaviour (@54) and its four parameters (@56–@62).
    /// Meaning of A–D depends on `blinkMode` (Bible BlinkMode 1=square,
    /// 2=triangle, 3=random; 0/-1 = steady-on).
    public let blinkMode: Int
    public let blinkValues: (a: Int, b: Int, c: Int, d: Int)

    /// How the base image's extra sprite sets are used. Decoded from
    /// `extraFrameFlags`; the first matching flag wins (the uses are mutually
    /// exclusive per the Bible, except banking+folding which we treat as banking).
    public enum ExtraFrames {
        case none
        case banking       // set 0 level, 1 = bank left, 2 = bank right
        case folding       // cycled on land/takeoff/hyperspace (deferred → level)
        case keyCarried    // 2nd set shown when not carrying key ships (deferred → level)
        case animation     // extra sets cycled in sequence at animDelay
    }
    public var extraFrames: ExtraFrames {
        if extraFrameFlags & 0x0001 != 0 { return .banking }
        if extraFrameFlags & 0x0002 != 0 { return .folding }
        if extraFrameFlags & 0x0004 != 0 { return .keyCarried }
        if extraFrameFlags & 0x0008 != 0 { return .animation }
        return .none
    }
    /// Flag 0x0040: while disabled the running-light intensity is zeroed. Sprite slot [2] of
    /// `Ship_UpdateVisualState` (base, engine glow, LIGHTS, weapon glow, alt, shield).
    public var hidesLightsWhenDisabled: Bool { extraFrameFlags & 0x0040 != 0 }
    /// Flag 0x0020: while disabled the ALT layer (slot [4]) is skipped entirely — it is not hidden,
    /// it just keeps its last drawn frame (the local gate is cleared, so neither the frame
    /// assignment nor the cycle runs).
    public var freezesAltWhenDisabled: Bool { extraFrameFlags & 0x0020 != 0 }
    /// Flag 0x0010 (with the 0x0008 animation mode): while disabled the animation timer
    /// stops advancing, so the hull PAUSES on its current frame. Without it a disabled
    /// animated hull keeps cycling.
    public var pausesAnimationWhenDisabled: Bool { extraFrameFlags & 0x0010 != 0 }
    /// Real weapon mount points, up to 4 per kind (unused slots repeat a
    /// placeholder position — callers should cross-reference `ShipRes.maxGuns`/
    /// `maxTurrets`/weapon count to know how many are actually meaningful).
    public let gunPoints: [ShanExitPoint]
    public let turretPoints: [ShanExitPoint]
    public let guidedPoints: [ShanExitPoint]
    public let beamPoints: [ShanExitPoint]
    /// Perspective foreshortening applied to exit points, as (x%, y%). EV Nova
    /// squishes a ¾-view hull's exit offsets by these factors — `upCompress`
    /// when the hull faces the upper half of the screen, `downCompress` when it
    /// faces the lower half. 100 = no compression (the common case). Fields
    /// @136–142; a stored 0 means "unset" and defaults to 100 (matches
    /// novaparse `ShanResource.ts`).
    public let upCompress: (x: Int, y: Int)
    public let downCompress: (x: Int, y: Int)

    public init(_ r: Resource) {
        id = r.id
        let d = r.data
        baseSpriteID = i16(d, 0)
        baseMaskID = i16(d, 2)
        altMaskID = i16(d, 14)
        engineMaskID = i16(d, 24)
        lightMaskID = i16(d, 32)
        weaponGlowMaskID = i16(d, 40)
        shieldMaskID = i16(d, 66)
        baseSetCount = i16(d, 4)
        baseWidth = i16(d, 6)
        baseHeight = i16(d, 8)
        engineSpriteID = i16(d, 22)
        engineWidth = i16(d, 26)
        engineHeight = i16(d, 28)
        lightSpriteID = i16(d, 30)
        lightWidth = i16(d, 34)
        lightHeight = i16(d, 36)
        weaponGlowSpriteID = i16(d, 38)
        weaponGlowWidth = i16(d, 42)
        weaponGlowHeight = i16(d, 44)
        shieldSpriteID = i16(d, 64)
        shieldWidth = i16(d, 68)
        shieldHeight = i16(d, 70)
        // Alt layer + base transparency, offsets from ResForge's shän TMPL #517
        // (@10 Transparency, @12 Alternating Sprite, @16 Alt Set Count,
        // @18 Alt Frame Size). Stock hulls leave the sprite id at -1.
        baseTransparency = max(0, min(32, i16(d, 10)))
        altSpriteID = i16(d, 12)
        altSetCount = max(0, i16(d, 16))
        altWidth = i16(d, 18)
        altHeight = i16(d, 20)
        let fps = i16(d, 52)
        framesPerSet = fps > 0 ? fps : 36        // guard against 0 → avoids div-by-0 downstream
        extraFrameFlags = i16(d, 46)
        animDelay = i16(d, 48)
        weapDecay = i16(d, 50)
        blinkMode = i16(d, 54)
        // The loader clamps the blink values the animation reads: mode 2's C
        // and mode 3's B to at most 31 (0x004b4ee0, C-3).
        let blinkB = i16(d, 58), blinkC = i16(d, 60)
        blinkValues = (a: i16(d, 56), b: blinkMode == 3 ? min(blinkB, 31) : blinkB,
                       c: blinkMode == 2 ? min(blinkC, 31) : blinkC, d: i16(d, 62))

        func points(xBase: Int, yBase: Int, zBase: Int) -> [ShanExitPoint] {
            (0..<4).map { i in
                ShanExitPoint(x: i16(d, xBase + i * 2), y: i16(d, yBase + i * 2), z: i16(d, zBase + i * 2))
            }
        }
        // x's then y's per point-kind (@72), then compress factors (@136-143),
        // then z's per point-kind (@144) — matches the on-disk field order.
        gunPoints = points(xBase: 72, yBase: 80, zBase: 144)
        turretPoints = points(xBase: 88, yBase: 96, zBase: 152)
        guidedPoints = points(xBase: 104, yBase: 112, zBase: 160)
        beamPoints = points(xBase: 120, yBase: 128, zBase: 168)
        // 0 on disk means "unset", and a negative value is read the same: → 100%.
        func comp(_ off: Int) -> Int { let v = i16(d, off); return v <= 0 ? 100 : v }
        upCompress = (x: comp(136), y: comp(138))
        downCompress = (x: comp(140), y: comp(142))
    }
}

// MARK: shïp — ship type & stats
//
// Full field layout verified against novaparse `ShipResource.ts` (the EV Nova
// reference parser). All big-endian. Note on **fuel**: EV Nova's ship resource
// stores a single blue-gauge resource at @10/@94 that novaparse labels "energy";
// in EV Nova this is the player-facing **Fuel** gauge (100 units = one hyperjump,
// also spent by afterburners). We name it `fuelCapacity`/`fuelRegen` accordingly.

public struct ShipRes {
    public let id: Int
    public let name: String

    // Cargo & mass
    public let cargoSpace: Int      // @0  base cargo hold, tons (always non-negative — see `blocksMassExpansion`)
    /// Bible `Holds`: "Put a negative sign in front of this value if you want
    /// to prevent the player from purchasing mass expansions." The sign is a
    /// flag, not part of the tonnage — `cargoSpace` above always holds the
    /// magnitude (a hull with `Holds = -100` has the same 100 tons of hold as
    /// one with `Holds = 100`; only this flag differs).
    public let blocksMassExpansion: Bool  // @0  sign bit of Holds
    public let freeMass: Int        // @12 free mass available for outfits, tons
    public let mass: Int            // @62 hull mass (inertia / scan)

    // Defenses
    public let shield: Int          // @2  max shield
    public let shieldRecharge: Int  // @16 shield regen stat (→ pts/sec via ×FPS/1000)
    public let armor: Int           // @14 max armor
    public let armorRecharge: Int   // @54 armor regen stat (0 for most hulls)
    /// `bööm` id for the mid-death "breaking up" explosion, or nil if none.
    public let breakupExplosionBoomID: Int?  // @56
    /// `bööm` id for the final death explosion — drives the kill-sound the
    /// player actually hears when a ship dies. Falls back to
    /// `breakupExplosionBoomID` when absent.
    public let finalExplosionBoomID: Int?    // @58

    // Flight
    public let acceleration: Int    // @4
    public let speed: Int           // @6  max speed
    public let turnRate: Int        // @8

    // Fuel (the blue gauge; novaparse "energy")
    public let fuelCapacity: Int    // @10 fuel units (100 = one jump)
    public let fuelRegen: Int       // @94 fuel regen stat (frames per unit; 0 = none)

    // Weapon mounts
    public let maxGuns: Int         // @42
    public let maxTurrets: Int      // @44

    // Economy / meta
    public let techLevel: Int       // @46
    /// `DispWeight` @60 (0x3c): the shipyard and hire lists run highest first.
    public let displayWeight: Int
    /// Purchase price, credits. A 4-byte `DLNG` at @48 — NOT the 2-byte @50 word
    /// it was long mis-decoded as, which silently dropped the high 16 bits and
    /// wrapped every hull over 32,767 cr (e.g. Fed Viper read −31,072 instead of
    /// its true 100,000). Escort hire/daily fees key off this, so the full width
    /// matters. Verified against raw bytes: Shuttle @48 = 0·65536+10000 = 10,000.
    public let cost: Int            // @48 DLNG (4 bytes)
    public let deathDelay: Int      // @52
    public let length: Int          // @64
    public let crew: Int            // @68
    public let podCount: Int        // @76 escape pods

    /// Default AI disposition (0 = none); a spawning `düde` overrides it.
    public let inherentAI: Int      // @66
    /// Combat rating — how tough this hull is, used for engagement odds/morale.
    public let strength: Int        // @70
    /// Raw `InherentGovt` field (@72). **Encoded** (Nova Bible): -1 = none;
    /// 128-383 = inherent of that govt for BOTH combat and attributes;
    /// 1128-1383 = inherent *attributes* govt = value-1000 (no combat govt);
    /// 2128-2383 = inherent *combat* govt = value-2000 (no attributes govt).
    /// Use `inherentCombatGovt` / `inherentAttributesGovt` — a raw value like
    /// 1130 is NOT a govt id (it means attributes govt 130).
    public let inherentGovt: Int    // @72
    /// The inherent **combat** govt (AI like/hate) decoded from `inherentGovt`,
    /// or -1 when the ship has none (the 1128-1383 attributes-only encoding).
    public var inherentCombatGovt: Int {
        switch inherentGovt {
        case 128...383:   return inherentGovt
        case 2128...2383: return inherentGovt - 2000
        default:          return -1
        }
    }
    /// The inherent **attributes** govt (voice, jamming, and — per the Bible —
    /// the status-bar interface) decoded from `inherentGovt`, or -1 when none
    /// (the 2128-2383 combat-only encoding).
    public var inherentAttributesGovt: Int {
        switch inherentGovt {
        case 128...383:   return inherentGovt
        case 1128...1383: return inherentGovt - 1000
        default:          return -1
        }
    }
    public let flags: UInt16        // @74
    /// "Show % armor on target display instead of 'Shields Down'" (Nova Bible,
    /// `shïp.Flags` 0x0100) — only relevant once the target's shields are fully
    /// depleted (0%); the target readout normally shows literal "Shields Down"
    /// text in that case, this flag substitutes the armor percentage instead.
    public var showArmorOnTargetDisplay: Bool { flags & 0x0100 != 0 }
    /// "Don't show armor or shield state on status display" (Nova Bible,
    /// `shïp.Flags` 0x0200) — the target readout omits the shield/armor line
    /// entirely for this ship type.
    public var hidesShieldArmorOnStatusDisplay: Bool { flags & 0x0200 != 0 }
    /// "The amount (in percent) to which this ship's pilots' skill varies" —
    /// EV Nova Bible. Clamped 1...50 as the loader stores it (0x004bd3c0), so
    /// even a 0 hull varies by 1 %.
    public let skillVar: Int        // @96
    /// Second flags field. Offset verified against novaparse `ShipResource.ts`
    /// (`flags2N`).
    public let flags2: UInt16       // @98
    /// "AI ships of this type will run away/dock if out of ammo for all
    /// ammo-using weapons" (EV Nova Bible, `shïp.Flags2` 0x0080).
    public var fleeWhenOutOfAmmo: Bool { flags2 & 0x0080 != 0 }
    /// `shïp` Flags2 0x0040 — "Ship is inertialess" (Nova Bible): no momentum, the
    /// hull's velocity tracks its heading with no drift. An `oütf` inertial-dampener
    /// (ModType 38) grants the same at runtime.
    public var inertialess: Bool { flags2 & 0x0040 != 0 }
    /// "The rate at which this ship type dissipates ionization charge. A
    /// value of 100 equals 1 point of ion energy per 1/30th of a second"
    /// (Bible). Offset verified against novaparse `ShipResource.ts` (`deionize`).
    public let deionize: Int        // @874
    /// `Deionize` as the loader stores it: ion charge shed per 1/30 s tick,
    /// `Deionize × 0.01`, with 0 or less read as a full 1.0 per tick.
    public var deionizePerTick: Double { deionize > 0 ? Double(deionize) * 0.01 : 1.0 }
    /// "The amount of ion charge at which a ship of this type will be
    /// considered 'fully ionized'" (Bible's IonizeMax). Offset verified
    /// against novaparse `ShipResource.ts` (`ionization`).
    public let ionizeMax: Int       // @876

    /// `KeyCarried` (@878, `RSID`): "The key carried ship type, used for
    /// interesting effects in the wëap and shän resources" (Bible). A hull that
    /// names one gains two data-driven behaviours: `wëap.Flags2` 0x0080 weapons
    /// only fire while one is still docked, and the `shän` `keyCarried` extra
    /// sprite set shows when none are. `< 128` = unset. Offset from `shïp`
    /// TMPL #518.
    public let keyCarriedShipID: Int
    /// Whether this hull declares a `KeyCarried` ship type at all.
    public var hasKeyCarriedShip: Bool { keyCarriedShipID >= 128 }

    /// Built-in weapons: (weapon id, count, ammo). Drives NPC + starting loadouts.
    public let weapons: [(id: Int, count: Int, ammo: Int)]
    /// Preinstalled outfits: (outfit id, count). These grant their stat mods and
    /// weapons on top of the hull's stock weapons.
    public let outfits: [(id: Int, count: Int)]

    // Mission/story-gated availability (Nova Bible; offsets verified against
    // ResForge's `shïp` TMPL — see docs/DATA_FORMAT.md). Distinct from
    // `techLevel`, which fully hides a hull; these default to "shown, greyed,
    // unpurchasable" (see `Flags3` 0x0100/0x0200 below). Unlike outfits, ships
    // have no documented `RequireGovt` — the Bible's shïp section never
    // mentions govt-scoped requirements, so `require` applies everywhere.
    public let contribute: UInt64   // @100 bits this hull contributes toward outfits'/ships' Require
    public let availBits: String    // @108 NCB control-bit test expression gating purchase
    /// `AppearOn` (@363, n0FF 255B, NCB **Test**): "Ships of this type will not
    /// show up in dude resources if this expression evaluates to false." Gates
    /// AI/düde spawning of this hull (offset TMPL #518-confirmed, contiguous after
    /// availBits@108: 108+255=363). Blank = always eligible.
    public let appearOn: String
    /// `OnPurchase` (@618, n100 256B, NCB **Set**): control-bit set expression run
    /// when the player buys this ship in the shipyard. Blank = no effect.
    public let onPurchase: String
    /// `OnCapture` (@976, n0FF 255B, NCB **Set**): run when the player captures a
    /// ship of this type (fires from the boarding/capture path). Blank = no effect.
    public let onCapture: String
    /// `OnRetire` (@1231, n0FF 255B, NCB **Set**): run when the player sells or
    /// replaces (trades in) a ship of this type. Blank = no effect.
    public let onRetire: String
    /// `shïp` +0x62e, 128 bytes: the long name the christening prompt uses when
    /// this hull is bought or is a new pilot's starting ship. Empty when the
    /// record doesn't carry one; callers then use the class display name.
    public let longName: String
    public let require: UInt64      // @896 bits that must be met (via owned outfits/current ship) to buy
    /// "The subtitle to show on the target display for this ship type" (Nova
    /// Bible). Offset verified against novaparse `ShipResource.ts` (`subtitle`)
    /// and real bytes: shïp #128 "Shuttle" carries the text "Version A" here.
    public let subtitle: String     // @1766, 64-byte NUL-terminated field
    public let flags3: UInt16       // @1830  0x0100 hide-if-unavailable · 0x0200 hide-if-require-unmet
    /// "The percent chance that a ship of this type will be available for
    /// purchase on a given day... A BuyRandom of 0 means this ship will never
    /// be made available for purchase" (Bible). @904, clamped 0...100.
    public let buyRandom: Int
    /// "The percent chance that a ship of this type will be available for
    /// hire in the bar on a given day. A HireRandom of 0 means this ship
    /// will never be made available for hire" (Bible). @906, `DWRD`, clamped
    /// 0...100. Same
    /// zero-means-never semantics as `buyRandom`; offset confirmed against a
    /// 284-ship sweep in docs/reverse-engineering/ESCORTS.md §2.2. Restock
    /// gating (day-seeded roll) is implemented for `buyRandom` in
    /// `NovaEconomy.swift`'s `onOfferToday` — a bar-hiring equivalent that
    /// consumes this field is not wired up here.
    public let hireRandom: Int
    /// "Which of the four categories of escorts to put this ship type into
    /// when organizing the escort control menu" (Bible's `EscortType`,
    /// unlabeled `DWRD` in the TMPL). @1842. -1 = Automatic, 0 = Fighter,
    /// 1 = Medium Ship, 2 = Warship, 3 = Freighter.
    public let escortCategory: Int
    /// `escortCategory` as the loader stores it (0x004bd3c0): 0...3 are kept;
    /// Automatic and any other value are inferred — freighter for InherentAI
    /// below 3, otherwise fighter / medium / warship by mass < 50 / < 200.
    public var escortClass: Int {
        if (0...3).contains(escortCategory) { return escortCategory }
        if inherentAI < 3 { return 3 }
        return mass < 50 ? 0 : mass < 200 ? 1 : 2
    }
    /// "ID of the ship class this ship can be upgraded to" (Bible's
    /// `UpgradeTo`). @1832, `RSID`. -1 = not upgradable.
    public let escortUpgradesTo: Int
    /// Credit cost to upgrade this escort to `escortUpgradesTo` (Bible's
    /// `EscUpgrdCost`). @1834, `DLNG`, 4 bytes.
    public let escortUpgradeCost: Int
    /// Credits paid out when this escort is sold/dismissed (Bible's
    /// `EscSellValue`). @1838, `DLNG`, 4 bytes. Empirically 0 for
    /// essentially every stock ship — per the Bible, "≤0 defaults to 10% of
    /// the ship's original Cost," so this raw field alone doesn't capture
    /// the effective sale value; the fallback math belongs to the
    /// behavior-layer (PilotStore) consumer, not this decode.
    public let escortSellValue: Int

    // MARK: Escort hire economics
    //
    // EV Nova charges a flat fee to hire an escort at a bar PLUS a recurring
    // daily fee while you keep it (captured/mission escorts are free). Neither
    // number is a resource field — both are engine-hardcoded and undocumented in
    // the Bible. The one confirmed relationship is that the daily fee is ~10% of
    // the hire price (community-documented). The hire↔Cost ratio is a chosen
    // constant: 10% of Cost, which keeps hiring well below buying (so capturing
    // stays the better play, per the wiki) and matches the lone community data
    // point. See docs/reverse-engineering/ESCORTS.md.

    /// Flat up-front price to hire this hull as an escort — 10% of `cost`.
    public var escortHireFee: Int { max(1, cost / 10) }
    /// Recurring upkeep for a **hired** escort of this hull: `trunc(cost ×
    /// 0.01)`, with no floor (0x004232d0, EC-20). Captured/mission escorts pay
    /// nothing.
    public var escortDailyFee: Int { Int(Double(cost) * 0.01) }

    public init(_ r: Resource) {
        id = r.id
        name = r.name.isEmpty ? "Ship \(r.id)" : r.name
        let d = r.data
        let holds = i16(d, 0)
        cargoSpace = abs(holds)
        blocksMassExpansion = holds < 0
        shield = i16(d, 2)
        acceleration = i16(d, 4)
        speed = i16(d, 6)
        turnRate = i16(d, 8)
        fuelCapacity = i16(d, 10)
        freeMass = i16(d, 12)
        armor = i16(d, 14)
        shieldRecharge = i16(d, 16)
        maxGuns = i16(d, 42)
        maxTurrets = i16(d, 44)
        techLevel = i16(d, 46)
        displayWeight = i16(d, 60)
        cost = i32(d, 48)
        deathDelay = i16(d, 52)
        armorRecharge = i16(d, 54)
        breakupExplosionBoomID = boomID(raw: i16(d, 56))
        finalExplosionBoomID = boomID(raw: i16(d, 58))
        mass = i16(d, 62)
        length = i16(d, 64)
        inherentAI = i16(d, 66)
        crew = i16(d, 68)
        strength = i16(d, 70)
        inherentGovt = i16(d, 72)
        flags = UInt16(truncatingIfNeeded: u16(d, 74))
        podCount = i16(d, 76)
        fuelRegen = i16(d, 94)
        skillVar = max(1, min(50, i16(d, 96)))
        flags2 = UInt16(truncatingIfNeeded: u16(d, 98))
        deionize = i16(d, 874)
        ionizeMax = i16(d, 876)
        contribute = u64(d, 100)
        availBits = cstr(d, 108, 255)
        appearOn = cstr(d, 363, 255)
        onPurchase = cstr(d, 618, 255)
        onCapture = cstr(d, 976, 255)
        onRetire = cstr(d, 1231, 255)
        longName = cstr(d, 1582, 128)
        require = u64(d, 896)
        subtitle = cstr(d, 1766, 64)
        flags3 = UInt16(truncatingIfNeeded: u16(d, 1830))
        buyRandom = max(0, min(100, i16(d, 904)))
        hireRandom = max(0, min(100, i16(d, 906)))
        escortUpgradesTo = i16(d, 1832)
        escortUpgradeCost = i32(d, 1834)
        escortSellValue = i32(d, 1838)
        escortCategory = i16(d, 1842)

        // Stock weapons: 4 primary slots (ids @18, counts @26, ammo @34) plus
        // 4 extended slots stored far down the resource (ids @1742, …).
        var w: [(Int, Int, Int)] = []
        for i in 0..<4 {
            let wid = i16(d, 18 + i * 2)
            if wid >= 128 { w.append((wid, i16(d, 26 + i * 2), i16(d, 34 + i * 2))) }
        }
        for i in 0..<4 {
            let wid = i16(d, 1742 + i * 2)
            if wid >= 128 { w.append((wid, i16(d, 1750 + i * 2), i16(d, 1758 + i * 2))) }
        }
        weapons = w

        keyCarriedShipID = i16(d, 878)

        // Preinstalled outfits: 4 slots (ids @78, counts @86) plus 4 more (@880/@888).
        var o: [(Int, Int)] = []
        for i in 0..<4 {
            let oid = i16(d, 78 + i * 2)
            if oid >= 128 { o.append((oid, max(1, i16(d, 86 + i * 2)))) }
        }
        for i in 0..<4 {
            let oid = i16(d, 880 + i * 2)
            if oid >= 128 { o.append((oid, max(1, i16(d, 888 + i * 2)))) }
        }
        outfits = o
    }

    /// Full-hide opt-ins (Bible `shïp.Flags3`): normally a locked hull still
    /// shows greyed-out; these bits mean "omit it from the shipyard list
    /// entirely" instead.
    public var hidesWhenLocked: Bool { flags3 & 0x0100 != 0 || flags3 & 0x0200 != 0 }
    /// `Flags3` 0x0100: hide the class while its Availability fails.
    public var hidesWhenUnavailable: Bool { flags3 & 0x0100 != 0 }
    /// `Flags3` 0x0200: hide the class while its Require bits fail.
    public var hidesWhenRequireUnmet: Bool { flags3 & 0x0200 != 0 }
    /// `Flags3` 0x4000: when listed, hides every later-index class with the
    /// same DispWeight.
    public var suppressesLaterSameWeight: Bool { flags3 & 0x4000 != 0 }
    /// Bible `Flags3` 0x0010: "Ship ignores gravity". The original engine never
    /// tests this bit, so the simulation doesn't either (FL-19).
    public var ignoresGravity: Bool { flags3 & 0x0010 != 0 }
    /// Bible `Flags3` 0x0020: "Ship ignores deadly stellars". The original
    /// reads it for gravity shielding too (0x0046e120 / 0x0046e210).
    public var ignoresDeadlyStellars: Bool { flags3 & 0x0020 != 0 }

    // Bits the original reads but no NovaSwift system consumes yet (LD-01);
    // see FIDELITY_PLAN.md for the items that will.

    /// `Flags` 0x0020: an AI ship may use its afterburner, rolled at spawn
    /// against its combat rating (`Ship_CanShipUseAfterburner` 0x0046b260).
    public var aiAfterburnerByRating: Bool { flags & 0x0020 != 0 }
    /// `Flags` 0x0040: an AI ship always may use its afterburner.
    public var aiAlwaysAfterburner: Bool { flags & 0x0040 != 0 }
    /// `Flags` 0x1000/0x2000/0x4000: turrets can't bear on targets in front,
    /// to the sides, or behind (`Weapon_IsTargetBearingInTurretBlindSpot` 0x0046b360).
    public var turretBlindFront: Bool { flags & 0x1000 != 0 }
    public var turretBlindSides: Bool { flags & 0x2000 != 0 }
    public var turretBlindRear: Bool { flags & 0x4000 != 0 }
    /// `Flags2` 0x0001: the AI swarms (follows a swarm mate at a lead).
    public var swarms: Bool { flags2 & 0x0001 != 0 }
    /// `Flags2` 0x0002: the AI holds off at most of its weapon range.
    public var keepsStandoffDistance: Bool { flags2 & 0x0002 != 0 }
    /// `Flags2` 0x0004: can't be targeted without a scanner that allows it.
    public var untargetable: Bool { flags2 & 0x0004 != 0 }
    /// `Flags2` 0x0100-0x2000: when an AI ship of this type cloaks
    /// (`Ship_UpdateShipCloakStateFromTraits` 0x00411d00).
    public var cloaksOnReload: Bool { flags2 & 0x0100 != 0 }
    public var cloaksWhenFleeing: Bool { flags2 & 0x0200 != 0 }
    public var cloaksWhenDeparting: Bool { flags2 & 0x0400 != 0 }
    public var cloaksWhenIdle: Bool { flags2 & 0x0800 != 0 }
    public var cloaksUntilClose: Bool { flags2 & 0x1000 != 0 }
    public var cloaksWhenDocking: Bool { flags2 & 0x2000 != 0 }
    /// `Flags2` 0x4000: re-cloaks when attacked.
    public var recloaksWhenAttacked: Bool { flags2 & 0x4000 != 0 }
    /// `Flags3` 0x0001 / 0x0002: an asteroid miner — destroys rocks, scoops
    /// their debris (`Ship_UpdateShipAiAsteroidMinerBehavior` 0x00402980).
    public var destroysAsteroids: Bool { flags3 & 0x0001 != 0 }
    public var scoopsAsteroidDebris: Bool { flags3 & 0x0002 != 0 }
}

// MARK: sÿst — star system (map position, hyperspace links, stellar objects)

/// A galaxy-map nebula (`nëbu`) — a coloured background region on the star map.
///
/// Layout reverse-engineered from the base data (Nova Data 5, ids 128–131):
/// the resource is 534 bytes but only the first four big-endian `int16`s carry
/// data — `x`, `y`, `width`, `height` — a top-left-anchored box in the **same
/// coordinate space as `sÿst`** (verified: the Holpa Nebula box (430,45)+251×298
/// contains the Holpa system at (486,120) and its neighbours). The graphic isn't
/// referenced in the resource; by convention each nebula owns a 7-id `PICT`
/// block at `9500 + 7·index` holding its zoom levels (¼/½/1×), the largest being
/// `9502 + 7·index` — see `NovaGame.nebulaImageID`.
public struct NebuRes {
    public let id: Int
    public let name: String
    public let x: Int
    public let y: Int
    public let width: Int
    public let height: Int
    /// `ActiveOn` (@8): NCB test; the nebula's OnExplore can fire only while
    /// it holds (empty = always).
    public let activeOn: String
    /// `OnExplore` (@263): NCB set run the first time the player reaches a
    /// system inside the nebula (OS-14).
    public let onExplore: String

    public init(_ r: Resource) {
        id = r.id
        name = r.name
        let d = r.data
        x = i16(d, 0)
        y = i16(d, 2)
        width = i16(d, 4)
        height = i16(d, 6)
        activeOn = cstr(d, 8, 255)
        onExplore = cstr(d, 263, 256)
    }
}

public struct SystRes {
    public let id: Int
    public let name: String
    public let x: Int
    public let y: Int
    public let links: [Int]  // ids of connected systems
    public let spobs: [Int]  // ids of stellar objects in this system
    /// What spawns here: (spawn id, probability). Positive id = `düde`; negative
    /// id = `flët` (fleet id = −value, so −128 → fleet 128).
    public let spawns: [(id: Int, prob: Int)]
    /// Roughly how many NPC ships populate the system at once.
    public let averageShips: Int
    /// Controlling government (−1 = independent/contested).
    public let government: Int
    /// How many asteroids to place in this system, 0-16 (`sÿst.Asteroids`).
    public let asteroidCount: Int
    /// `Message` (@104): index into `STR#` 1000 of the message-buoy text shown to
    /// the player on entering this system; -1 = no buoy. Verified against real
    /// data (Kania -1, Tichel 1, …).
    public let message: Int
    /// `Person1-8` (@110, 8×int16): përs ids that are *guaranteed* to appear in
    /// this system (designers pin story/bounty characters to fixed locations).
    /// Filtered to valid ids (>=128). Verified: Sol pins #128/#227/#156/#299
    /// (Terrapin, Valkyrie, Drifting Derelict, Galadriel).
    public let pinnedPersons: [Int]
    /// `Person1-8` paired with their `%Prob` (@126, 8×int16, clamped 0...100
    /// by the loader): each slot appears with that percent chance (AI-11).
    /// Slots with an id below 128 are dropped.
    public let persons: [(id: Int, chance: Int)]
    /// `sÿst.Interference` (Bible): "How thick the static in the system should
    /// be. 0 is no static, 100 is complete sensor blackout." Degrades radar /
    /// sensor range (see `World` detection). @108, confirmed against real data
    /// (0-100, sits right after Asteroids@106).
    public let interference: Int
    /// `sÿst.Murk` (Bible): "The murkiness of the system (0-100). Zero will
    /// cause everything to appear normally — 100 will cause the player to
    /// question their current glasses prescription. A value less than zero is
    /// equivalent to zero murk but also hides the starfield." A visual fog
    /// depth for the renderer. @146, confirmed against real data (sits right
    /// before AstTypes@148).
    public let murk: Int
    /// `sÿst.BkgndColor` (Bible): "The system's background color, encoded the
    /// same as HTML colors. (RRGGBB) …set to zero for pure black." The space
    /// backdrop tint that gives nebula regions their colored/murky look. @142
    /// (4 bytes `0x00RRGGBB`, same on-disk shape as `ïntf` colors), confirmed
    /// against real data: Vell-os space carries dark greens (`0x000C07`…),
    /// murky Auroran systems a dark red (`0x19090F`), Kipa/Cipa/Zipa a gray
    /// (`0x0A0A0A`), and every un-tinted system is zero.
    public let backgroundColor: NovaColor
    /// Which `röid` type ids (128-143) are enabled for this system, per the
    /// `AstTypes` bitmask.
    public let asteroidTypeIDs: [Int]
    /// Reactive reinforcement fleet: `flët` id to summon as backup when
    /// allies are outmatched (Bible's `ReinfFleet`). @406, `RSID`. -1 = none.
    /// Distinct from `spawns`/`fleetSpawns` (ambient background traffic) —
    /// see docs/reverse-engineering/FLEETS.md §5. No reactive summon
    /// mechanism consumes this yet; only `gövt.MaxOdds`-driven pre-fight
    /// gating exists today (`AIBrain.favorableOdds`).
    public let reinforcementFleet: Int
    /// Delay, in frames, before `reinforcementFleet` arrives after being
    /// triggered (Bible's `ReinfTime`). @408, `DWRD`.
    public let reinforcementDelay: Int
    /// Minimum interval, in days, between `reinforcementFleet` regenerations
    /// (Bible's `ReinfIntrval`). @410, `DWRD`.
    public let reinforcementRegen: Int
    /// `sÿst.Visibility` (@150, 256-byte NCB **test** expression): when it
    /// evaluates false against the player's control bits, the whole system is
    /// hidden from the map and can't be entered — EV Nova's mechanism for making
    /// systems appear/disappear mid-game (new territory opening up, or replacing
    /// a system with an identical-coordinate copy for a "the system changed"
    /// illusion; Bible §sÿst "Visibility"). Empty = always visible. Offset
    /// cross-validated: every surrounding `sÿst` field the decoder already reads
    /// (`links@4`, `spobs@36`, `spawns@68`, `murk@146`, `reinfFleet@406`…) lands
    /// exactly where computed from the ResForge `sÿst` TMPL (#521) field order.
    public let visibility: String

    /// Spawn entries that reference dudes directly.
    public var dudeSpawns: [(dudeID: Int, prob: Int)] {
        spawns.filter { $0.id >= 128 }.map { (dudeID: $0.id, prob: $0.prob) }
    }
    /// Spawn entries that reference fleets.
    public var fleetSpawns: [(fleetID: Int, prob: Int)] {
        spawns.filter { $0.id < 0 }.map { (fleetID: -$0.id, prob: $0.prob) }
    }

    public init(_ r: Resource) {
        id = r.id
        name = r.name.isEmpty ? "System \(r.id)" : r.name
        let d = r.data
        x = i16(d, 0)
        y = i16(d, 2)
        links = (0..<16).map { i16(d, 4 + $0 * 2) }.filter { $0 >= 128 }
        spobs = (0..<16).map { i16(d, 36 + $0 * 2) }.filter { $0 >= 128 }
        // Spawn table: 8 ids @68, 8 probs @84 (verified: real Federation system
        // probabilities sum to 100), avg ship count @100, government @102.
        var sp: [(Int, Int)] = []
        for i in 0..<8 {
            let sid = i16(d, 68 + i * 2)
            let prob = i16(d, 84 + i * 2)
            if sid != -1 && sid != 0 && prob > 0 { sp.append((sid, prob)) }
        }
        spawns = sp
        averageShips = i16(d, 100)
        government = i16(d, 102)
        message = i16(d, 104)
        asteroidCount = max(0, min(16, i16(d, 106)))
        interference = i16(d, 108)
        pinnedPersons = (0..<8).map { i16(d, 110 + $0 * 2) }.filter { $0 >= 128 }
        persons = (0..<8).map { (id: i16(d, 110 + $0 * 2), chance: max(0, min(100, i16(d, 126 + $0 * 2)))) }
            .filter { $0.id >= 128 }
        // BkgndColor @142: 4 bytes 0x00RRGGBB (first byte padding), right
        // between the Person block and Murk@146.
        if d.count >= 146 {
            let cb = d.startIndex + 142
            backgroundColor = NovaColor(r: d[cb + 1], g: d[cb + 2], b: d[cb + 3])
        } else {
            backgroundColor = NovaColor(r: 0, g: 0, b: 0)
        }
        murk = i16(d, 146)
        // AstTypes: two bitmask bytes. @148 ("roidTypes1") bits 0-7 select röid
        // 136-143 (dust/crystal); @149 ("roidTypes2") bits 0-7 select röid
        // 128-135 (metal/ice) — offsets and bit→id mapping verified against the
        // real sÿst TMPL (#521) and the Bible's "AstTypes" field table.
        let roidTypes1 = d.count > 148 ? Int(d[d.startIndex + 148]) : 0
        let roidTypes2 = d.count > 149 ? Int(d[d.startIndex + 149]) : 0
        var types: [Int] = []
        for bit in 0..<8 where (roidTypes2 >> bit) & 1 == 1 { types.append(128 + bit) }
        for bit in 0..<8 where (roidTypes1 >> bit) & 1 == 1 { types.append(136 + bit) }
        asteroidTypeIDs = types
        reinforcementFleet = i16(d, 406)
        reinforcementDelay = i16(d, 408)
        reinforcementRegen = i16(d, 410)
        visibility = cstr(d, 150, 256)
    }
}

// MARK: röid — asteroid type (strength, yield, fragmentation)

/// One of the 16 asteroid types (`röid` #128-143). Fields verified byte-for-byte
/// against the real TMPL (#516, `novaswift-extract tmpl … 516`) and the Nova Bible's
/// "The röid resource" section.
public struct RoidRes {
    public let id: Int
    public let name: String
    /// Equivalent to armor for ships.
    public let strength: Int
    /// Frame-advance rate through the 36-frame rotation sheet; 100 = 30 fps.
    public let spinRate: Int
    /// 0-5 = standard cargo type, 1000+ = jünk id, -1 = none.
    public let yieldType: Int
    /// Average resource-box yield on destruction, ±50%.
    public let yieldQty: Int
    public let partCount: Int
    public let partColor: NovaColor
    /// Sub-asteroid types to fragment into on death (-1 = none). If both are
    /// set, Nova randomly picks between them per fragment.
    public let fragType1: Int
    public let fragType2: Int
    /// Average number of sub-asteroids on death, ±50% (0 = no fragmentation).
    public let fragCount: Int
    /// `bööm` id (0-63, +1000 for the spark variant), -1 = none.
    public let explodeType: Int
    public let mass: Int

    /// The rock's death explosion resolved to a real `bööm` resource id (or nil),
    /// applying the standard raw→id convention like `wëap`/`shïp` explosion fields.
    public var explosionBoomID: Int? { boomID(raw: explodeType) }

    public init(_ r: Resource) {
        id = r.id
        name = r.name.isEmpty ? "Asteroid \(r.id)" : r.name
        let d = r.data
        strength = i16(d, 0)
        spinRate = i16(d, 2)
        yieldType = i16(d, 4)
        yieldQty = i16(d, 6)
        partCount = i16(d, 8)
        if d.count >= 14 {
            let b = d.startIndex + 10
            partColor = NovaColor(r: d[b + 1], g: d[b + 2], b: d[b + 3])
        } else {
            partColor = NovaColor(r: 0, g: 0, b: 0)
        }
        fragType1 = i16(d, 14)
        fragType2 = i16(d, 16)
        fragCount = i16(d, 18)
        explodeType = i16(d, 20)
        mass = i16(d, 22)
    }
}

// MARK: spöb — stellar object (planet / station placed in a system)

public struct SpobRes {
    public let id: Int
    public let name: String
    public let x: Int
    public let y: Int
    public let graphicSpinID: Int  // → spïn id for the planet sprite
    public let flags: UInt32
    public let techLevel: Int
    public let government: Int
    public let landingPictID: Int
    /// The raw Graphic field (@4, 0...63); landing art falls back to PICT `10000 + it` (0x0048e970).
    public let graphicRaw: Int
    /// Custom ambient `snd ` id for this stellar's spaceport (e.g. a station's
    /// own hum), or nil to use no special ambience. Verified empirically: Holpa
    /// Station (#299, government #129 "Auroran Empire") carries id 10033,
    /// "Auroran station.SFIL" — a real, thematically-correct pairing.
    public let ambientSoundID: Int?
    /// `Flags2` (`spöb` @32, a two-byte `WORV` — the authoritative layout from
    /// ResForge's `spöb` TMPL #520, cross-checked empirically: all 23 named
    /// "Wormhole" spöbs carry `0x2000` and all 35 "HG-*" hypergates `0x1000`).
    ///
    /// Note this used to be read as `u32@30`, which spans `DefCount`@30 *and*
    /// this field; every bit the Bible defines is ≤ `0x2000`, so the two agree on
    /// the low word and the old form only differed in junk high bits. Read
    /// exactly now so a future high-bit test can't silently pick up `DefCount`.
    ///
    /// Bits: `0x0001` show first frame between every other, `0x0002` pick frames
    /// randomly, `0x0010` loop ambient sound, `0x0020` always dominated,
    /// `0x0040` starts destroyed, `0x0080` animate only when destroyed,
    /// `0x0100` deadly, `0x0200` fires weapon only when provoked, `0x0400`
    /// player can sell any outfit here, `0x1000` hypergate, `0x2000` wormhole.
    public let flags2: UInt32
    /// `HyperLink1-8` (@38, eight `int16`s): the `spöb` ids of the other
    /// hypergates/wormholes this gate connects to (−1/0 = unused; a wormhole
    /// with all −1 connects randomly). Empty for a non-gate stellar.
    public let hyperLinks: [Int]
    /// The eight raw `HyperLink` slots in slot order (−1 where empty), duplicates and
    /// out-of-range values kept (OS-06: `FUN_0046ebb0` counts slots whose stellar id is in
    /// 0…2047, and a wormhole draws over the raw slots).
    public let hyperLinkSlots: [Int]
    /// The slots whose stellar id is in 0…2047 (resource ids 128…2175), duplicates kept.
    public var validHyperLinkSlots: [Int] { hyperLinkSlots.filter { (128...2175).contains($0) } }

    // MARK: Domination / Demand Tribute (Nova Bible; offsets verified against
    // TMPL #520 + real data — see docs/reverse-engineering/DOMINATION.md).

    /// `Tribute` (@10, `int16`): what a *dominated* stellar pays the player, in
    /// credits **per day** (auto-added by the day clock, not collected on
    /// landing). `-1`/`0` = the default payout, `1000 × TechLevel` (see
    /// `dailyTributeAmount`); `≥1` = exactly that many credits/day.
    public let tribute: Int
    /// `DefenseDude` (@28, `RSID`): the `düde` class this stellar launches to
    /// defend itself when the player demands tribute. `< 128` = no defense fleet
    /// (the stellar can't be forced into submission by combat).
    public let defenseDude: Int
    /// `DefCount` (@30) raw value. EV Nova decimal-packs this: a value `> 1000`
    /// launches defenders in *waves* — the last digit is the ships-per-wave, and
    /// the leading digits with 1 subtracted from the first digit are the total
    /// fleet size (Bible: `1082` → 4 waves of 2 = 8 total; `2005` → waves of 5,
    /// 100 total). Verified: Earth `7006` → 600 total, 6/wave. Decoded into
    /// `defenseTotal`/`defenseWaveSize` below.
    public let defenseCountRaw: Int

    /// `OnDominate` (@54, 255-byte NCB set expression): control bits set when the
    /// player successfully dominates this stellar. Empty = none.
    public let onDominate: String
    /// `OnRelease` (@309, 255-byte NCB set expression): control bits set when the
    /// stellar is released from the player's domination. Empty = none.
    public let onRelease: String
    /// `OnDestroy` (@582, 255-byte NCB set expression): control bits set when the
    /// stellar is destroyed (by weapon fire or a mission `Y` op). Empty = none.
    /// Offset cross-validated: every surrounding `spöb` field the existing
    /// decoder reads (`hyperLinks@38`, `graphic@4`, `minStatus@22`…) lands
    /// exactly where computed from the ResForge `spöb` TMPL (#520) field order.
    public let onDestroy: String
    /// `OnRegen` (@837, 255-byte NCB set expression): control bits set when the
    /// stellar regenerates after being destroyed (a mission `U` op). Empty = none.
    public let onRegen: String
    /// `DestroyedGraphic` (@576, `int16`): the graphic shown once this stellar is
    /// destroyed — a wreck / debris field. `-1` (or ≤0) = invulnerable / no wreck
    /// art. Same 0–63 → `spïn` mapping as `graphicSpinID`. Offset from the same
    /// verified `spöb` TMPL chain that puts `OnDestroy`@582 (576 + DeadType 2 +
    /// RegenTime 2 + Explosion 2 = 582).
    public let destroyedGraphicRaw: Int
    /// `Weapon` (@570, `RSID`): the `wëap` this stellar fires at ships hostile to
    /// its government — planetary/station defense guns. `-1` (any `< 128`) = the
    /// stellar is unarmed. Offset from the same verified TMPL #520 chain as its
    /// neighbours: `OnRelease`@309 ends at 564, then Landing Fee `DLNG`@564,
    /// Gravity `DWRD`@568, Weapon `RSID`@570, Strength `DLNG`@572 — landing
    /// `DestroyedGraphic` exactly at its verified @576.
    public let defenseWeaponRaw: Int
    /// `Strength` (@572, `int32`): the stellar's armor — how much weapon damage
    /// it takes before being destroyed. TMPL: `0` (or below) = invulnerable.
    public let strength: Int
    /// `Landing Fee` (@564, `DLNG`): "The fee that is deducted from the player's
    /// credits when landing" (Bible). 0 = free. Offset straight from TMPL #520.
    public let landingFee: Int
    /// `Gravity` (@568, `DWRD`): "The stellar's gravity - 0 for none, positive
    /// for stellars that [pull ships in]" (Bible; the TMPL adds the dry warning
    /// "Confuses AI, not recommended"). Negative values push ships away. A hull
    /// with `shïp.Flags3` 0x0010 or a fitted `oütf` ModType 41 ignores it.
    public let gravity: Int
    /// `Regenerate Time` (@578, `DWRD`, the Bible's `DeadTime`): "The amount of
    /// time a stellar remains destroyed before it [comes back]", in **days**.
    /// TMPL CASE: `-1` = never regenerates. `nil` here means never.
    public let regenerationDays: Int?
    /// `Explosion` (@580, `DWRD`): the explosion played when this stellar is
    /// destroyed. TMPL: `-1` none, `0...63` a single `bööm`, `1000...1063` the
    /// same `bööm` plus a scatter of sparks. Decoded into `explosionBoomID` /
    /// `explosionHasSparks` below.
    public let explosionRaw: Int
    /// `Animation Delay` (@34, `DWRD`): frames (in 30ths of a second) between
    /// animation frames for an animated stellar. `<= 0` = not animated.
    public let animationDelay: Int
    /// `First Frame Bias` (@36, `DWRD`): "delay multiplier for first frame" — a
    /// value > 1 holds frame 0 that many times longer than the rest, so a
    /// rotating beacon can rest between sweeps. `<= 1` = no bias.
    public let frame0Bias: Int

    /// The `bööm` id this stellar detonates when destroyed, or nil for none.
    /// Same `0...63 → 128+` mapping the rest of the data uses; the `1000+` band
    /// selects the same explosion with sparks (see `explosionHasSparks`).
    public var explosionBoomID: Int? { boomID(raw: explosionRaw >= 1000 ? explosionRaw - 1000 : explosionRaw) }
    /// TMPL: an `Explosion` in the `1000...1063` band means "Explosion + Sparks".
    public var explosionHasSparks: Bool { explosionRaw >= 1000 }
    /// `Flags2` 0x0040: "Starts destroyed" — this stellar begins every new game
    /// already blown up (revealed later by story, or by its regeneration timer).
    public var startsDestroyed: Bool { flags2 & 0x0040 != 0 }
    /// `Flags2` 0x0400: "Player can sell any outfits here" — this outfitter buys
    /// back items it doesn't itself stock, rather than only its own inventory.
    public var buysAnyOutfit: Bool { flags2 & 0x0400 != 0 }
    /// `Flags2` 0x0010: "Loop ambient sound" — hold `ambientSoundID` as a
    /// continuous bed rather than a one-shot sting on landing.
    public var loopsAmbientSound: Bool { flags2 & 0x0010 != 0 }
    /// `Flags2` 0x0001: "Show first frame between every other" — an animated
    /// stellar that returns to frame 0 between each subsequent frame.
    public var showsFirstFrameBetween: Bool { flags2 & 0x0001 != 0 }
    /// `Flags2` 0x0002: "Pick frames randomly" rather than cycling in order.
    public var picksFramesRandomly: Bool { flags2 & 0x0002 != 0 }
    /// `Flags2` 0x0080: "Animate only when destroyed" — the wreck flickers, the
    /// intact stellar doesn't.
    public var animatesOnlyWhenDestroyed: Bool { flags2 & 0x0080 != 0 }
    /// This stellar has an authored frame animation at all.
    public var isAnimated: Bool { animationDelay > 0 }
    /// Whether a stellar destroyed on `destroyedOn` should be back by `now`.
    /// Never true when the stellar doesn't regenerate.
    public func hasRegenerated(destroyedDayCount: Int, nowDayCount: Int) -> Bool {
        guard let days = regenerationDays, days >= 0 else { return false }
        return nowDayCount - destroyedDayCount >= days
    }
    /// The `spïn` id of the destroyed/wreck graphic, or nil when the stellar has
    /// none (`-1`/≤0 → invulnerable, shown as simply *gone* when destroyed).
    public var destroyedGraphicSpinID: Int? {
        guard destroyedGraphicRaw > 0 else { return nil }
        return destroyedGraphicRaw + 1000
    }
    /// `spöb.Flags` 0x0080 — the stellar can *only* be landed on once destroyed
    /// (a hidden base revealed when its cover is blown). Hidden/unlandable until
    /// then; visible + landable after.
    public var landableOnlyWhenDestroyed: Bool { flags & 0x0080 != 0 }

    /// Total number of ships in this stellar's defense fleet (decoded from
    /// `defenseCountRaw`). 0 = no defenders.
    public var defenseTotal: Int {
        guard defenseCountRaw > 0 else { return 0 }
        guard defenseCountRaw > 1000 else { return defenseCountRaw }  // small count = launched at once
        // Waves: last digit = wave size; leading digits minus 1 from the first
        // digit = total. e.g. 7006 → lead 700, first digit 7→6 → 600.
        let lead = defenseCountRaw / 10
        let places = Int(pow(10.0, Double(String(lead).count - 1)))
        return lead - places
    }
    /// Ships launched per defense wave (decoded from `defenseCountRaw`). For a
    /// small (`≤1000`) count the whole fleet launches at once, so the wave size
    /// equals the total.
    public var defenseWaveSize: Int {
        guard defenseCountRaw > 1000 else { return max(1, defenseTotal) }
        return max(1, defenseCountRaw % 10)
    }
    /// This stellar fields a defense fleet, so it can be forced to submit by
    /// destroying its defenders (the Demand-Tribute flow).
    public var hasDefenseFleet: Bool { defenseDude >= 128 && defenseTotal > 0 }
    /// The `wëap` id this stellar defends itself with, or nil when unarmed
    /// (`Weapon < 128` — the TMPL's `-1` plus any other non-resource value).
    public var defenseWeaponID: Int? { defenseWeaponRaw >= 128 ? defenseWeaponRaw : nil }
    /// `Flags2 0x0200` (TMPL: "Fires weapon only when provoked"): an armed
    /// stellar that holds fire until the shooter's side has actually been
    /// provoked, rather than opening up on any passing enemy of its government.
    public var firesWeaponOnlyWhenProvoked: Bool { flags2 & 0x0200 != 0 }
    /// TMPL `Strength` CASE: "Invulnerable=0" — a stellar with no positive
    /// strength can't be destroyed by weapon fire.
    public var isInvulnerable: Bool { strength <= 0 }
    /// `Flags2 0x0020`: the stellar begins the game already dominated by the
    /// player ("all your base are belong to us").
    public var startsDominated: Bool { flags2 & 0x0020 != 0 }
    /// The tribute this stellar pays per day once dominated, resolving the
    /// `-1`/`0` "default" sentinel to the Bible's `1000 × TechLevel`.
    public var dailyTributeAmount: Int { tribute >= 1 ? tribute : max(0, 1000 * techLevel) }

    /// `MinStatus` (@22, `int16`): the point on your legal record with this
    /// stellar's `government` at or below which you're denied landing clearance
    /// (Nova Bible): `-32767` = always land, `-1…-32766` = "you can be this evil
    /// before we shun you", `0…32766` = "we have to like you this much", `32767`
    /// = never land. Ignored by the base game when the stellar is uninhabited —
    /// but the stock hypergates (govt #183 "Hypergate") all carry `32767`, so
    /// gate access is a *clearance* mechanic: gates run the same ladder as a
    /// planet (`LandedServices.landingClearance`, EC-04) and stay shut unless
    /// a waiver in it applies.
    public let minStatus: Int

    /// For a gate, the fixed angle (degrees, `0..<360`) at which ships emerge
    /// from it — the Bible repurposes `CustSndID` (@26) for this on hypergates
    /// and wormholes. `nil` = emerge in a random direction (any out-of-range
    /// value), or a non-gate stellar. HG-V01 (#1400) carries `120`.
    public let gateEmergeAngle: Double?

    /// This stellar is a hypergate (lands → pick a connected hypergate).
    public var isHypergate: Bool { flags2 & 0x1000 != 0 }
    /// This stellar is a wormhole (lands → transported to a linked wormhole).
    public var isWormhole: Bool { flags2 & 0x2000 != 0 }
    public var isGate: Bool { isHypergate || isWormhole }
    /// Bible `Flags2` 0x0100: "Stellar is deadly - all ships that touch it are
    /// destroyed immediately." Verified empirically alongside `isHypergate`/
    /// `isWormhole` above (same `flags2` field, same 0x1000/0x2000 bits
    /// confirmed against every real HG-*/Wormhole stellar in the base game);
    /// no stock stellar sets this particular bit, but the field itself reads
    /// correctly.
    public var isDeadly: Bool { flags2 & 0x0100 != 0 }

    /// Gates are always something the player can fly to and set down on, even
    /// when the stock data flags them a "station"/uninhabited (HG-V01 is flagged
    /// a station) — landing on one is how you *use* it. Non-gates fall back to
    /// the normal landable test.
    public var isLandableStellar: Bool { isGate || isLandable }

    public init(_ r: Resource) {
        id = r.id
        name = r.name.isEmpty ? "Planet \(r.id)" : r.name
        let d = r.data
        x = i16(d, 0)
        y = i16(d, 2)
        // Stellar art is spïn Graphic + 1000 (0x004b0a30).
        graphicSpinID = i16(d, 4) + 1000
        flags = u32(d, 6)
        techLevel = i16(d, 12)
        government = i16(d, 20)
        landingPictID = u16(d, 24)
        graphicRaw = i16(d, 4)
        minStatus = i16(d, 22)
        let flags2v = UInt32(u16(d, 32))
        flags2 = flags2v
        // @26 (CustSndID) is an ambient-sound id on ordinary stellars but the
        // ships-emerge angle on gates (Bible) — so a gate has no ambient sound,
        // and its @26 becomes the emerge angle (nil = random / out-of-range).
        let rawCust = i16(d, 26)
        let isGateStellar = flags2v & 0x3000 != 0
        ambientSoundID = (isGateStellar || rawCust == -1) ? nil : rawCust
        gateEmergeAngle = (isGateStellar && (0...359).contains(rawCust)) ? Double(rawCust) : nil
        let rawSlots = (0..<8).map { i16(d, 38 + $0 * 2) }
        hyperLinkSlots = rawSlots
        hyperLinks = rawSlots.filter { $0 >= 128 }
        tribute = i16(d, 10)
        defenseDude = i16(d, 28)
        defenseCountRaw = i16(d, 30)
        onDominate = cstr(d, 54, 255)
        onRelease = cstr(d, 309, 255)
        onDestroy = cstr(d, 582, 255)
        onRegen = cstr(d, 837, 255)
        destroyedGraphicRaw = i16(d, 576)
        defenseWeaponRaw = i16(d, 570)
        strength = i32(d, 572)
        landingFee = max(0, i32(d, 564))
        gravity = i16(d, 568)
        let regen = i16(d, 578)
        regenerationDays = regen < 0 ? nil : regen
        explosionRaw = i16(d, 580)
        animationDelay = i16(d, 34)
        frame0Bias = i16(d, 36)
    }
}

// MARK: High-level accessor over a resolved ResourceCollection

/// Decode results shared by every copy of a `NovaGame` built from the same
/// `ResourceCollection`. Parsing a resource's raw bytes into its typed `...Res`
/// form (and decoding RLE sprite sheets) is pure and idempotent, so it only
/// ever needs to happen once — without this, views that read e.g. `outfits()`
/// several times per render (the Outfitter/Shipyard grids) re-parse the whole
/// catalog on every read. A class (not a `var` on the struct) so the cache
/// survives `NovaGame` being copied around by value.
private final class NovaGameCache {
    let lock = NSLock()
    var ships: [ShipRes]?
    var outfits: [OutfRes]?
    var govts: [GovtRes]?
    /// Decoded sprite sheets keyed by the `rlëD` resource id they were decoded
    /// from — so art shared by several ships/planets/weapons decodes at most once,
    /// and hulls, engine glows, shields, planets, wrecks, shots and asteroids all
    /// draw from one pool. A `nil` value is a negative cache (known missing or
    /// undecodable), so a bad id is only ever chased down once.
    var rleSheets: [Int: SpriteSheet?] = [:]
    /// Collision masks keyed by `rlëD` id (WP-17); `nil` = known missing.
    var rleMasks: [Int: SpriteMaskSet?] = [:]
    /// PICT + mask sprite sheets (no `rlëD`), keyed by sprite/mask/frame size/count.
    var pictSheets: [String: SpriteSheet?] = [:]
    /// `spöb` id → the id of the system that lists it in its `spobs`. Built once
    /// (walking every system) so gate transport can resolve a linked gate's
    /// destination system without re-scanning the galaxy each time.
    var spobSystemIndex: [Int: Int]?
    /// system id → its hyperspace neighbours, with every declared link closed in
    /// both directions (see `NovaGame.systemNeighbors`). Built once by walking
    /// every system's `links`.
    var systemNeighborIndex: [Int: [Int]]?
    /// Every system's government, declared links and twin group, as the
    /// legal-record rules read them (see `NovaGame.reputationMap()`).
    var reputationMap: ReputationMap?
    /// wëap id → the `oütf` that installs it (ModType 1) and the `oütf` that
    /// loads ammo for it (ModType 3). Built once by walking the outfit catalog;
    /// see `NovaGame.outfitInstalling(weapon:)`.
    var weaponOutfitIndex: (installs: [Int: Int], ammo: [Int: Int])?
    /// Cross-launch cache of decoded sheets on disk; nil when no writable cache
    /// location exists. Set once at `NovaGame` init.
    var diskCache: SpriteDiskCache?
    /// Derived tables other modules build once per data set (see `NovaGame.memo`).
    var memo: [String: Any] = [:]
}

/// Typed, indexed view of a merged `ResourceCollection`. Decodes resource bodies
/// on demand and resolves cross-references (e.g. a ship → its sprite).
public struct NovaGame {
    public let resources: ResourceCollection
    /// `EVNova.ini` `[<STR# id>] S<n>` overrides (see `IniStringOverrides`),
    /// consulted before every STR# lookup as the original does. Empty by default.
    public var iniStringOverrides: [Int: [Int: String]] = [:]
    private let cache = NovaGameCache()
    public init(_ resources: ResourceCollection, spriteCache: SpriteDiskCache? = nil) {
        self.resources = resources
        cache.diskCache = spriteCache
    }

    /// Decode the sprite sheet in `rlëD` resource `rleID`, memoised in RAM and —
    /// when a disk cache is attached — persisted across launches so the RLE
    /// decode is paid at most once, ever. The decode runs **outside** the cache
    /// lock: it's the one genuinely expensive step, and holding the mutex across
    /// it would serialise concurrent prewarm threads (and any scene build racing
    /// prewarm) into single-file. The small window where two threads decode the
    /// same id is harmless — the result is pure and identical.
    private func decodedRLE(_ rleID: Int) -> SpriteSheet? {
        cache.lock.lock()
        if let hit = cache.rleSheets[rleID] { cache.lock.unlock(); return hit }
        let disk = cache.diskCache
        cache.lock.unlock()

        var sheet: SpriteSheet?
        if let cached = disk?.load(rleID) {
            sheet = cached
        } else if let data = resources.resource(NovaType.rleD, rleID)?.data {
            sheet = try? RLED.decode(data)
            if let sheet { disk?.store(rleID, sheet) }
        } else if let data = resources.resource(NovaType.rle8, rleID)?.data {
            // Direct colour, so the original would have wanted an rlëD. A plug-in
            // that only shipped the 8-bit sheet still has art to show.
            sheet = try? RLE8.decode(data)
            if let sheet { disk?.store(rleID, sheet) }
        }

        cache.lock.lock()
        cache.rleSheets[rleID] = .some(sheet)
        cache.lock.unlock()
        return sheet
    }

    /// The 1-bit opaque masks of every frame of `rlëD` `rleID`, built once and
    /// kept (WP-17). Masks are a few KB per sheet, so `flushSpriteSheets`
    /// leaves them alone.
    public func collisionMask(rleID: Int) -> SpriteMaskSet? {
        cache.lock.lock()
        if let hit = cache.rleMasks[rleID] { cache.lock.unlock(); return hit }
        cache.lock.unlock()
        let mask: SpriteMaskSet?
        if let data = resources.resource(NovaType.rleD, rleID)?.data {
            mask = try? RLED.decodeMasks(data)
        } else if let data = resources.resource(NovaType.rle8, rleID)?.data, let sheet = try? RLE8.decode(data) {
            mask = SpriteMaskSet.opaquePixels(of: sheet)
        } else {
            mask = nil
        }
        cache.lock.lock(); cache.rleMasks[rleID] = .some(mask); cache.lock.unlock()
        return mask
    }

    /// A hull's base-sprite collision mask, resolved like `shipSprite`.
    public func shipCollisionMask(_ shipID: Int) -> SpriteMaskSet? {
        guard let shan = shan(shipID) else { return nil }
        if resources.resource(NovaType.rleD, shan.baseSpriteID) != nil
            || resources.resource(NovaType.rle8, shan.baseSpriteID) != nil {
            return collisionMask(rleID: shan.baseSpriteID)
        }
        return shipSprite(shipID).map(PICTSpriteSheet.masks(of:))
    }

    /// A stellar's collision mask, resolved like `spobSprite`.
    public func spobCollisionMask(_ spobID: Int) -> SpriteMaskSet? {
        guard let spob = spob(spobID) else { return nil }
        if let spin = spin(spob.graphicSpinID), resources.resource(NovaType.rleD, spin.spriteID) != nil {
            return collisionMask(rleID: spin.spriteID)
        }
        if resources.resource(NovaType.rleD, spob.graphicSpinID) != nil {
            return collisionMask(rleID: spob.graphicSpinID)
        }
        return nil
    }

    /// A shot graphic's collision mask, resolved like `weaponSprite(spinID:)`.
    public func weaponCollisionMask(spinID: Int) -> SpriteMaskSet? {
        guard let spin = spin(spinID) else { return nil }
        if resources.resource(NovaType.rleD, spin.spriteID) != nil {
            return collisionMask(rleID: spin.spriteID)
        }
        return spinSheet(spinID).map(PICTSpriteSheet.masks(of:))
    }

    /// Release every decoded sprite sheet held in RAM (hulls, engine glows,
    /// shields, planets, wrecks, shots, asteroids). The pool grows with the
    /// unique art seen over a session and is the single largest RAM consumer —
    /// full decoded RGBA surfaces — so this is the lever for memory-pressure
    /// response. Cheap to undo: each sheet re-decodes on next access, and when a
    /// disk cache is attached that's a fast mmap + decompress rather than a fresh
    /// RLE decode. Returns the number of entries released (for logging).
    @discardableResult
    public func flushSpriteSheets() -> Int {
        cache.lock.lock(); defer { cache.lock.unlock() }
        let released = cache.rleSheets.count + cache.pictSheets.count
        cache.rleSheets.removeAll(keepingCapacity: false)
        cache.pictSheets.removeAll(keepingCapacity: false)
        return released
    }

    public func ship(_ id: Int) -> ShipRes? { resources.resource(NovaType.ship, id).map(ShipRes.init) }
    public func ships() -> [ShipRes] {
        cache.lock.lock(); defer { cache.lock.unlock() }
        if let cached = cache.ships { return cached }
        let v = resources.resources(of: NovaType.ship).map(ShipRes.init)
        cache.ships = v
        return v
    }
    public func spin(_ id: Int) -> SpinRes? { resources.resource(NovaType.spin, id).map(SpinRes.init) }
    public func shan(_ id: Int) -> ShanRes? { resources.resource(NovaType.shan, id).map(ShanRes.init) }
    public func system(_ id: Int) -> SystRes? { resources.resource(NovaType.syst, id).map(SystRes.init) }
    public func systems() -> [SystRes] { resources.resources(of: NovaType.syst).map(SystRes.init) }
    public func nebulae() -> [NebuRes] { resources.resources(of: NovaType.nebula).map(NebuRes.init) }
    /// Highest-resolution `PICT` id for the nebula at `index` (id − 128): the
    /// last of its 7-id block. Callers fall back to `-1`/`-2` if it's absent.
    public func nebulaImageID(index: Int) -> Int { 9502 + 7 * index }
    public func spob(_ id: Int) -> SpobRes? { resources.resource(NovaType.spob, id).map(SpobRes.init) }
    public func spobs() -> [SpobRes] { resources.resources(of: NovaType.spob).map(SpobRes.init) }

    /// The id of the system that contains `spobID`, or nil if no system lists it.
    /// Backed by a one-time index over every system's `spobs` (see `spobSystemIndex`).
    public func systemContaining(spob spobID: Int) -> Int? {
        cache.lock.lock(); defer { cache.lock.unlock() }
        if cache.spobSystemIndex == nil {
            var idx: [Int: Int] = [:]
            for sys in resources.resources(of: NovaType.syst).map(SystRes.init) {
                for sp in sys.spobs where idx[sp] == nil { idx[sp] = sys.id }
            }
            cache.spobSystemIndex = idx
        }
        return cache.spobSystemIndex?[spobID]
    }

    /// The system that owns `spobID` while the systems in `hidden` are out of
    /// the galaxy — `NovaResources_EvaluateAvailability` 0x00448090 step 3:
    /// systems are walked in ascending index; a visible system not already
    /// claimed claims its whole same-position twin group and then takes every
    /// stellar it lists that has no owner yet. So a stellar belongs to the
    /// lowest-index **visible** system that lists it, and only the first
    /// visible member of a twin group claims stellars. When no visible system
    /// owns it, the first system listing it at all (the second loop of
    /// `System_FindSystemContainingStellar` 0x0046e790).
    public func systemContaining(spob spobID: Int, hidden: Set<Int>) -> Int? {
        let groups = reputationMap().groups
        var claimed = Set<Int>()
        for row in ownerTable() where !hidden.contains(row.id) && !claimed.contains(row.id) {
            for member in groups[row.id] ?? [row.id] { claimed.insert(member) }
            if row.spobs.contains(spobID) { return row.id }
        }
        return systemContaining(spob: spobID)
    }

    /// The first visible member of `systemID`'s twin group (lowest id first),
    /// or nil — `System_ResolveVisibleSystemForTravel` 0x0046b920. It walks
    /// the chain from its root, so a visible system with a lower visible twin
    /// resolves to that twin.
    public func visibleTwin(of systemID: Int, hidden: Set<Int>) -> Int? {
        (reputationMap().groups[systemID] ?? [systemID]).first { !hidden.contains($0) }
    }

    /// Every system as (id, stellars), ascending — the walk order of the
    /// ownership pass. Built once.
    private func ownerTable() -> [(id: Int, spobs: [Int])] {
        memo("NovaGame.ownerTable") {
            systems().sorted { $0.id < $1.id }.map { (id: $0.id, spobs: $0.spobs) }
        }
    }

    /// The systems whose `Visibility` NCB test is non-empty, as (id, test),
    /// ascending. Every other system is always visible. Built once.
    public func visibilityGatedSystems() -> [(id: Int, test: String)] {
        memo("NovaGame.visibilityGatedSystems") {
            systems().filter { !$0.visibility.isEmpty }.sorted { $0.id < $1.id }.map { (id: $0.id, test: $0.visibility) }
        }
    }

    /// A value derived from this data set, built once by `build` and kept for the
    /// life of the game data under `key`. Lets other modules cache their own
    /// lookup tables (e.g. the story engine's mission geography) without each
    /// short-lived caller re-decoding every resource.
    public func memo<T>(_ key: String, _ build: () -> T) -> T {
        cache.lock.lock()
        if let hit = cache.memo[key] as? T { cache.lock.unlock(); return hit }
        cache.lock.unlock()
        let value = build()
        cache.lock.lock(); cache.memo[key] = value; cache.lock.unlock()
        return value
    }

    /// Every system one hyperspace jump from `systemID`, **both ways along every
    /// link**. Use this — not `SystRes.links` — anywhere a jump, a course plot or
    /// a map line is decided.
    ///
    /// The Bible describes hyperlinks as bidirectional ("each system can be
    /// linked to up to 16 other systems, and the player can make hyperspace jumps
    /// **back and forth** between them"), so the data only ever declares a link
    /// from one end and relies on the engine to close the pair. 49 of the base
    /// game's 1812 declared links are one-sided — and they cluster exactly where
    /// it hurts, on the alternate story-state copies of a system. Tuatha, which
    /// holds New Ireland, ships as four `sÿst` variants gated on control bits
    /// 850/851/852: the first (#185) is listed by its neighbour HJG-1034, and
    /// #762/#763/#764 are not. Following links one-way, the moment the storyline
    /// flipped b850 New Ireland became unreachable — no route would plot to it
    /// even while a mission was sending the player there. Same shape for Evlei,
    /// Glimmer, Koria and the Polaris/Auroran variants.
    ///
    /// Backed by a one-time symmetric index over every system (see
    /// `systemNeighborIndex`); the result is sorted for a stable jump/route order.
    public func systemNeighbors(_ systemID: Int) -> [Int] {
        cache.lock.lock(); defer { cache.lock.unlock() }
        if cache.systemNeighborIndex == nil {
            var idx: [Int: Set<Int>] = [:]
            for sys in resources.resources(of: NovaType.syst).map(SystRes.init) {
                for link in sys.links where link != sys.id {
                    idx[sys.id, default: []].insert(link)
                    idx[link, default: []].insert(sys.id)
                }
            }
            cache.systemNeighborIndex = idx.mapValues { $0.sorted() }
        }
        return cache.systemNeighborIndex?[systemID] ?? []
    }

    /// The galaxy as the per-system legal record reads it (EC-02): each
    /// system's owner, its *declared* links in slot order (the reputation
    /// flood follows them one way, unlike `systemNeighbors`), and its
    /// same-position twin group. Built once.
    public func reputationMap() -> ReputationMap {
        cache.lock.lock(); defer { cache.lock.unlock() }
        if let map = cache.reputationMap { return map }
        let map = ReputationMap(systems: resources.resources(of: NovaType.syst).map(SystRes.init).map {
            ReputationMap.System(id: $0.id, govt: $0.government, x: $0.x, y: $0.y, links: $0.links)
        })
        cache.reputationMap = map
        return map
    }

    /// The `oütf` that *is* weapon `weaponID` — the outfit whose ModType 1
    /// ("a weapon") names it, e.g. wëap #128 Light Blaster → oütf #128 Light
    /// Blaster. Lowest outfit id wins when several install the same weapon.
    ///
    /// This is the bridge between a hull's stock armament and the player's
    /// inventory. `shïp.WeapType` holds *weapon* ids, and the Bible introduces
    /// those fields as "which stock weapons to put on your ship when you first
    /// buy it" — they belong to the buyer, not to the hull, exactly like
    /// `DefaultItems`. To be seen, counted against gun mounts, and sold, they
    /// have to become owned `oütf` ids, which is what this resolves. Every one
    /// of the 851 stock-weapon entries in the base data maps; a plug-in that
    /// arms a hull with a weapon no outfit sells returns nil here and keeps that
    /// weapon inherent to the hull (see `loadout(shipID:…:includeHullWeapons:)`).
    public func outfitInstalling(weapon weaponID: Int) -> Int? {
        weaponOutfitIndex().installs[weaponID]
    }

    /// The `oütf` that loads ammunition for weapon `weaponID` (ModType 3), if
    /// any — the companion to `outfitInstalling(weapon:)` for a hull's `AmmoLoad`.
    public func outfitLoadingAmmo(for weaponID: Int) -> Int? {
        weaponOutfitIndex().ammo[weaponID]
    }

    private func weaponOutfitIndex() -> (installs: [Int: Int], ammo: [Int: Int]) {
        cache.lock.lock(); defer { cache.lock.unlock() }
        if let cached = cache.weaponOutfitIndex { return cached }
        var installs: [Int: Int] = [:], ammo: [Int: Int] = [:]
        for o in resources.resources(of: NovaType.outfit).map(OutfRes.init).sorted(by: { $0.id < $1.id }) {
            for w in o.grantedWeapons where installs[w] == nil { installs[w] = o.id }
            for w in o.ammoFor where ammo[w] == nil { ammo[w] = o.id }
        }
        let built = (installs: installs, ammo: ammo)
        cache.weaponOutfitIndex = built
        return built
    }

    /// The destinations a hypergate offers: for each valid `HyperLink` gate, the
    /// linked gate's `spöb` and the system that holds it. Skips links that don't
    /// resolve to a real gate in a real system (bad/self data), deduped by
    /// destination system so the galaxy map draws one line per reachable system.
    /// `hidden` is the systems the story hides: a gate's system is found
    /// visible-first (`System_FindSystemContainingStellar` 0x0046e790).
    public func gateDestinations(from gate: SpobRes, hidden: Set<Int> = []) -> [(gateSpobID: Int, systemID: Int)] {
        var seenSystems = Set<Int>()
        var out: [(Int, Int)] = []
        for linkID in gate.hyperLinks {
            guard linkID != gate.id, let linked = spob(linkID), linked.isGate,
                  let sysID = systemContaining(spob: linkID, hidden: hidden), seenSystems.insert(sysID).inserted
            else { continue }
            out.append((linkID, sysID))
        }
        return out
    }

    /// What entering a wormhole does (`Stellar_EnterWormhole` 0x00456ca0; OS-06).
    public enum WormholeOutcome: Equatable, Sendable {
        /// "Unable to use this wormhole" (STR# 2002 #84 + #86): no usable exit.
        case unusable
        /// The draw landed on a hole the rules refuse; the ship stays put.
        case stayPut
        case exit(gateSpobID: Int, systemID: Int)
    }

    /// The wormhole exit draw. `rand(n)` draws `0..<n` (`NovaRandom_Range`).
    ///
    /// - Linked (some `HyperLink` slot holds a stellar id in 0…2047, `FUN_0046ebb0`): at least one
    ///   such slot's destination must resolve to a visible system, else it fails. Then
    ///   `rand(8)` walks the raw slots until the chosen slot names a stellar that has a system.
    ///   A hidden system can be chosen, a duplicated slot is twice as likely, and the far stellar
    ///   need not be a gate.
    /// - Link-less: some other available wormhole in a different system must itself be link-less
    ///   and sit in a visible system, else it fails. Then one `rand(0x800)` stellar draw, redrawn
    ///   until it lands on an available wormhole in another system (linked or not); that hole is
    ///   used only when it is link-less and its system is visible, otherwise the ship stays put.
    public func wormholeExit(from wormhole: SpobRes, currentSystem: Int? = nil,
                             isVisible: (Int) -> Bool = { _ in true },
                             isAvailable: (SpobRes) -> Bool = { _ in true },
                             rand: (Int) -> Int) -> WormholeOutcome {
        let hidden = Set(visibilityGatedSystems().map(\.id).filter { !isVisible($0) })
        let slots = wormhole.hyperLinkSlots
        let valid = wormhole.validHyperLinkSlots
        if !valid.isEmpty {
            let visibleCount = valid.filter { id in
                systemContaining(spob: id, hidden: hidden).map(isVisible) ?? false
            }.count
            guard visibleCount > 0 else { return .unusable }
            for _ in 0..<100_000 {
                let id = slots[min(slots.count - 1, max(0, rand(8)))]
                guard (128...2175).contains(id), let sys = systemContaining(spob: id, hidden: hidden) else { continue }
                return .exit(gateSpobID: id, systemID: sys)
            }
            return .unusable
        }
        let here = currentSystem ?? systemContaining(spob: wormhole.id, hidden: hidden)
        var others: [Int: (spob: SpobRes, system: Int)] = [:]
        for s in spobs() where s.isWormhole && isAvailable(s) {
            guard let sys = systemContaining(spob: s.id, hidden: hidden), sys != here else { continue }
            others[s.id] = (s, sys)
        }
        guard others.values.contains(where: { $0.spob.validHyperLinkSlots.isEmpty && isVisible($0.system) }) else {
            return .unusable
        }
        var picked: (spob: SpobRes, system: Int)?
        for _ in 0..<100_000 {
            if let hit = others[128 + rand(0x800)] { picked = hit; break }
        }
        if picked == nil, let first = others.keys.sorted().first { picked = others[first] }
        guard let hole = picked, hole.spob.validHyperLinkSlots.isEmpty, isVisible(hole.system) else { return .stayPut }
        return .exit(gateSpobID: hole.spob.id, systemID: hole.system)
    }

    // AI-driving resources.
    public func govt(_ id: Int) -> GovtRes? { resources.resource(NovaType.govt, id).map(GovtRes.init) }
    public func govts() -> [GovtRes] {
        cache.lock.lock(); defer { cache.lock.unlock() }
        if let cached = cache.govts { return cached }
        let v = resources.resources(of: NovaType.govt).map(GovtRes.init)
        cache.govts = v
        return v
    }
    public func dude(_ id: Int) -> DudeRes? { resources.resource(NovaType.dude, id).map(DudeRes.init) }
    public func dudes() -> [DudeRes] { resources.resources(of: NovaType.dude).map(DudeRes.init) }
    public func fleet(_ id: Int) -> FleetRes? { resources.resource(NovaType.fleet, id).map(FleetRes.init) }
    public func fleets() -> [FleetRes] { resources.resources(of: NovaType.fleet).map(FleetRes.init) }
    public func weapon(_ id: Int) -> WeapRes? { resources.resource(NovaType.weapon, id).map(WeapRes.init) }
    public func weapons() -> [WeapRes] { resources.resources(of: NovaType.weapon).map(WeapRes.init) }
    public func boom(_ id: Int) -> BoomRes? { resources.resource(NovaType.boom, id).map(BoomRes.init) }

    /// A hull's death-explosion `snd` id: prefers the final explosion's sound,
    /// falling back to the breakup explosion's if the final one has none.
    public func deathExplosionSoundID(_ ship: ShipRes) -> Int? {
        [ship.finalExplosionBoomID, ship.breakupExplosionBoomID]
            .compactMap { $0 }
            .compactMap { boom($0)?.soundID }
            .first
    }
    public func outfit(_ id: Int) -> OutfRes? { resources.resource(NovaType.outfit, id).map(OutfRes.init) }
    public func outfits() -> [OutfRes] {
        cache.lock.lock(); defer { cache.lock.unlock() }
        if let cached = cache.outfits { return cached }
        let v = resources.resources(of: NovaType.outfit).map(OutfRes.init)
        cache.outfits = v
        return v
    }

    // Starting scenarios (chär). Base ships one; plug-ins add more.
    public func character(_ id: Int) -> CharRes? { resources.resource(NovaType.char, id).map(CharRes.init) }
    public func characters() -> [CharRes] { resources.resources(of: NovaType.char).map(CharRes.init) }
    /// Scenarios to show in a new-pilot picker: hidden ("."-prefixed) scenarios are
    /// dropped when at least one visible scenario exists; otherwise all are shown.
    /// Sorted by id (the default character first if flagged).
    public func selectableScenarios() -> [CharRes] {
        let all = characters().sorted { ($0.isDefault ? 0 : 1, $0.id) < ($1.isDefault ? 0 : 1, $1.id) }
        let visible = all.filter { !$0.isHidden }
        return visible.isEmpty ? all : visible
    }

    // Story / mission resources (see MissionModels.swift).
    public func mission(_ id: Int) -> MissionRes? { resources.resource(NovaType.mission, id).map(MissionRes.init) }
    public func missions() -> [MissionRes] { resources.resources(of: NovaType.mission).map(MissionRes.init) }
    public func cron(_ id: Int) -> CronRes? { resources.resource(NovaType.cron, id).map(CronRes.init) }
    public func crons() -> [CronRes] { resources.resources(of: NovaType.cron).map(CronRes.init) }
    public func rank(_ id: Int) -> RankRes? { resources.resource(NovaType.rank, id).map(RankRes.init) }
    public func ranks() -> [RankRes] { resources.resources(of: NovaType.rank).map(RankRes.init) }
    public func roid(_ id: Int) -> RoidRes? { resources.resource(NovaType.roid, id).map(RoidRes.init) }
    public func roids() -> [RoidRes] { resources.resources(of: NovaType.roid).map(RoidRes.init) }
    public func desc(_ id: Int) -> DescRes? { resources.resource(NovaType.desc, id).map(DescRes.init) }
    public func stringList(_ id: Int) -> StringListRes? {
        guard let list = resources.resource(NovaType.strList, id).map(StringListRes.init) else { return nil }
        guard let ini = iniStringOverrides[id] else { return list }
        return list.applying(ini)
    }
    /// The buoy text for a `sÿst.Message` value (`System_ShowSystemEventMessage`
    /// 0x00467cf0): `STR ` message+999 if present, else `STR# 1000` entry
    /// `message`, which is 1-based. Nil for Message ≤ 0 or an empty string.
    public func systemMessageText(_ message: Int) -> String? {
        guard message > 0 else { return nil }
        let text = singleString(message + 999) ?? stringList(1000).flatMap { list in
            message <= list.strings.count ? list.strings[message - 1] : nil
        }
        guard let text, !text.isEmpty else { return nil }
        return text
    }
    /// The narrative text of a `dësc` resource, or "" if absent.
    ///
    /// `dësc` bodies are mutable: they can embed `{bXXX …}` / `{G …}` / `{P …}`
    /// conditionals that Nova resolves as it draws them. Every caller wants the
    /// resolved text, so resolve here rather than at each display site — passing
    /// the player's control bits and gender through `context` when they're known.
    public func descText(_ id: Int, context: NovaTextContext = .init()) -> String {
        guard let raw = desc(id)?.text else { return "" }
        let text = NovaDescFormatter.render(raw, context: context)
        // Any loaded `l33t` resource switches the easter egg on (0x004c6d50).
        if !resources.resources(of: FourCharCode("l33t")!).isEmpty {
            return NovaDescFormatter.leetSpeak(text) { Int.random(in: 0..<3) }
        }
        return text
    }

    /// Resolve a ship's base hull sprite: shïp id → shän (same id) → rlëD.
    ///
    /// For **ships**, the shän's base-image id references the `rlëD` directly (the
    /// spïn indirection is used for planets / weapons / asteroids, not hulls). We
    /// therefore try the direct `rlëD` first and only fall back through spïn if the
    /// data numbers it that way.
    public func shipSpriteData(_ shipID: Int) -> (spin: SpinRes?, rleD: Data)? {
        guard let shan = shan(shipID) else { return nil }
        if let rle = resources.resource(NovaType.rleD, shan.baseSpriteID)?.data {
            return (nil, rle)
        }
        if let spin = spin(shan.baseSpriteID),
           let rle = resources.resource(NovaType.rleD, spin.spriteID)?.data {
            return (spin, rle)
        }
        return nil
    }

    /// A `ppat` pixel pattern (UI background tile) as a one-frame image, or nil
    /// when absent or not one the original accepts (`Resource_LoadPixPat`).
    public func pixPatSheet(_ id: Int) -> SpriteSheet? {
        guard let data = (resources.resource(NovaType.ppat, id) ?? resources.resource(NovaType.ppatAlt, id))?.data
        else { return nil }
        return try? PixPat.decode(data)
    }

    /// The sheet for a sprite id the way the original loads every sprite: the
    /// `rlëD` with that id when it exists, otherwise a PICT sheet cut into
    /// `frameWidth`×`frameHeight` frames with mask PICT `maskID` as its alpha
    /// (`Sprite_CreateFromSpriteSheetResources` 0x00474ab0). `frameCount` 0
    /// derives the count from the PICT's size. nil (logged) when neither works.
    public func spriteSheet(spriteID: Int, maskID: Int, frameWidth: Int, frameHeight: Int,
                            frameCount: Int) -> SpriteSheet? {
        var sheet = loadSpriteSheet(spriteID: spriteID, maskID: maskID, frameWidth: frameWidth,
                                    frameHeight: frameHeight, frameCount: frameCount)
        sheet?.sourceSpriteID = spriteID
        return sheet
    }

    private func loadSpriteSheet(spriteID: Int, maskID: Int, frameWidth: Int, frameHeight: Int,
                                 frameCount: Int) -> SpriteSheet? {
        if resources.resource(NovaType.rleD, spriteID) != nil || resources.resource(NovaType.rle8, spriteID) != nil {
            return decodedRLE(spriteID)
        }
        let key = "\(spriteID)/\(maskID)/\(frameWidth)/\(frameHeight)/\(frameCount)"
        cache.lock.lock()
        if let hit = cache.pictSheets[key] { cache.lock.unlock(); return hit }
        cache.lock.unlock()
        let sheet = buildPICTSheet(spriteID: spriteID, maskID: maskID, frameWidth: frameWidth,
                                   frameHeight: frameHeight, frameCount: frameCount)
        cache.lock.lock(); cache.pictSheets[key] = .some(sheet); cache.lock.unlock()
        return sheet
    }

    private func buildPICTSheet(spriteID: Int, maskID: Int, frameWidth: Int, frameHeight: Int,
                                frameCount: Int) -> SpriteSheet? {
        guard let imageData = resources.resource(NovaType.pict, spriteID)?.data,
              let image = PICT.decodeLogged(imageData, id: spriteID) else { return nil }
        guard let maskData = resources.resource(NovaType.pict, maskID)?.data else {
            Log.graphics.error("PICT sprite \(spriteID, privacy: .public): mask PICT \(maskID, privacy: .public) not found")
            return nil
        }
        // The exe's same-image mask path (0x00479250) is a stub that fails.
        guard spriteID != maskID else {
            Log.graphics.error("PICT sprite \(spriteID, privacy: .public): sprite and mask are the same PICT")
            return nil
        }
        guard let mask = PICT.decodeLogged(maskData, id: maskID) else { return nil }
        do {
            return try PICTSpriteSheet.slice(image: image, mask: mask, frameWidth: frameWidth,
                                             frameHeight: frameHeight, frameCount: frameCount)
        } catch {
            Log.graphics.error("PICT sprite \(spriteID, privacy: .public): \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// A spïn's sheet: its sprite id as `rlëD`, or its PICT + mask grid.
    public func spinSheet(_ spinID: Int) -> SpriteSheet? {
        guard let spin = spin(spinID) else { return nil }
        return spriteSheet(spriteID: spin.spriteID, maskID: spin.maskID,
                           frameWidth: spin.tileWidth, frameHeight: spin.tileHeight, frameCount: 0)
    }

    /// Decode a ship's base hull sprite sheet, if available: the shän base
    /// image as `rlëD`, else its PICT sheet with the base mask, FramesPer ×
    /// base sets frames (0x004b4ee0). Cached.
    public func shipSprite(_ shipID: Int) -> SpriteSheet? {
        guard let shan = shan(shipID) else { return nil }
        return spriteSheet(spriteID: shan.baseSpriteID, maskID: shan.baseMaskID,
                           frameWidth: shan.baseWidth, frameHeight: shan.baseHeight,
                           frameCount: shan.framesPerSet * max(1, shan.baseSetCount))
    }

    /// Decode a ship's real, per-hull-authored engine-glow overlay sprite (the
    /// `shän` engine layer), if this hull has one. Same rotation-frame layout
    /// as the base hull sprite — index it with the same `spriteFrame`.
    public func engineGlowSprite(_ shipID: Int) -> SpriteSheet? {
        guard let shan = shan(shipID), shan.engineSpriteID > 0 else { return nil }
        return spriteSheet(spriteID: shan.engineSpriteID, maskID: shan.engineMaskID,
                           frameWidth: shan.engineWidth, frameHeight: shan.engineHeight,
                           frameCount: shan.framesPerSet * max(1, shan.baseSetCount))
    }

    /// Decode a ship's shield-bubble overlay sprite (the `shän` shield layer),
    /// if this hull defines one. Base-game hulls leave `shieldSpriteID` at -1;
    /// the "Shields" graphics plug-in populates it. A PICT shield sheet takes
    /// its frame count from the picture's size, as in the original.
    public func shieldSprite(_ shipID: Int) -> SpriteSheet? {
        guard let shan = shan(shipID), shan.shieldSpriteID > 0 else { return nil }
        return spriteSheet(spriteID: shan.shieldSpriteID, maskID: shan.shieldMaskID,
                           frameWidth: shan.shieldWidth, frameHeight: shan.shieldHeight, frameCount: 0)
    }

    /// Decode a ship's running-lights overlay sprite (the `shän` light layer), if
    /// present. Shares the base hull's frame layout.
    public func lightSprite(_ shipID: Int) -> SpriteSheet? {
        guard let shan = shan(shipID), shan.lightSpriteID > 0 else { return nil }
        return spriteSheet(spriteID: shan.lightSpriteID, maskID: shan.lightMaskID,
                           frameWidth: shan.lightWidth, frameHeight: shan.lightHeight,
                           frameCount: shan.framesPerSet * max(1, shan.baseSetCount))
    }

    /// Decode a ship's weapon-glow overlay sprite (the `shän` weapon layer), if
    /// present. Shares the base frame layout like the engine/light layers.
    public func weaponGlowSprite(_ shipID: Int) -> SpriteSheet? {
        guard let shan = shan(shipID), shan.weaponGlowSpriteID > 0 else { return nil }
        return spriteSheet(spriteID: shan.weaponGlowSpriteID, maskID: shan.weaponGlowMaskID,
                           frameWidth: shan.weaponGlowWidth, frameHeight: shan.weaponGlowHeight,
                           frameCount: shan.framesPerSet * max(1, shan.baseSetCount))
    }

    /// Decode a ship's alternating-sprite overlay (the `shän` alt layer), if this
    /// hull defines one: `altSetCount` sets of FramesPer frames.
    public func altSprite(_ shipID: Int) -> SpriteSheet? {
        guard let shan = shan(shipID), shan.hasAltLayer else { return nil }
        return spriteSheet(spriteID: shan.altSpriteID, maskID: shan.altMaskID,
                           frameWidth: shan.altWidth, frameHeight: shan.altHeight,
                           frameCount: shan.framesPerSet * shan.altSetCount)
    }

    // MARK: Stellar objects

    /// Resolve a stellar object's sprite: spöb.Graphic → spïn (Graphic + 1000)
    /// → `rlëD` or PICT sheet (0x004b0a30). No spïn, no sprite.
    public func spobSprite(_ spobID: Int) -> SpriteSheet? {
        guard let spob = spob(spobID) else { return nil }
        return spinSheet(spob.graphicSpinID)
    }

    /// Resolve a stellar's **destroyed** (wreck) sprite: `spöb.DestroyedGraphic`
    /// → `spïn` (+1000). nil when the stellar has no wreck art (the renderer
    /// then just drops it from the system when destroyed).
    public func spobDestroyedSprite(_ spobID: Int) -> SpriteSheet? {
        guard let spob = spob(spobID), let spinID = spob.destroyedGraphicSpinID else { return nil }
        return spinSheet(spinID)
    }

    /// Resolve a weapon's shot graphic (`wëap.graphicSpinID` → `spïn`) into a
    /// sprite sheet. As in the original (0x004ad960), only through the spïn.
    public func weaponSprite(spinID: Int) -> SpriteSheet? {
        spinSheet(spinID)
    }

    /// Resolve a `bööm` explosion's animation: `bööm` id → its `graphicSpinID`
    /// (`spïn`, already offset +400 at decode) → sheet, plus the bööm's
    /// `animationRate`. nil when the bööm or its spïn is absent.
    public func boomSprite(_ boomID: Int) -> (sheet: SpriteSheet, animationRate: Int)? {
        guard let b = boom(boomID), let sheet = spinSheet(b.graphicSpinID) else { return nil }
        return (sheet, b.animationRate)
    }

    /// Resolve an asteroid type's rotating rock sprite: `röid` id → `spïn`
    /// (fixed offset `röidID + 672`, the 800-815 asteroid spïn range).
    public func asteroidSprite(_ roidID: Int) -> SpriteSheet? {
        spinSheet(roidID + 672)
    }

    /// The background star sprite (`spïn` #700 "Stars").
    public func starfieldSprite() -> SpriteSheet? {
        spinSheet(700)
    }

    /// A reasonable starting system when the pilot's start isn't known: the most
    /// populated system (most stellar objects), so there's something to see.
    public func startingSystem() -> SystRes? {
        systems().filter { !$0.spobs.isEmpty }.max { $0.spobs.count < $1.spobs.count }
    }

    /// The stellar objects of a system, decoded, with sprites where available.
    public func stellarObjects(in systemID: Int) -> [(spob: SpobRes, sprite: SpriteSheet?)] {
        guard let system = system(systemID) else { return [] }
        return system.spobs.compactMap { id in
            guard let s = spob(id) else { return nil }
            return (s, spobSprite(id))
        }
    }

    // MARK: Audio

    /// All `snd ` resource ids present in the loaded data, ascending.
    public func soundIDs() -> [Int] { resources.resources(of: NovaType.snd).map(\.id) }

    /// The name of a `snd ` resource, if any (useful for a sound browser).
    public func soundName(_ id: Int) -> String? {
        guard let r = resources.resource(NovaType.snd, id), !r.name.isEmpty else { return nil }
        return r.name
    }

    /// Decode a `snd ` resource into playable PCM. Returns nil if the resource is
    /// missing or uses an encoding we don't support.
    public func sound(_ id: Int) -> NovaSound? {
        guard let r = resources.resource(NovaType.snd, id) else { return nil }
        return try? SndDecoder.decode(r.data)
    }

    // MARK: Prewarming

    /// Eagerly decodes the catalog data + sprites that would otherwise be
    /// parsed lazily on first access (e.g. the first Shipyard/Outfitter visit,
    /// or the first time a hull is seen after a jump), populating the caches
    /// above so gameplay only ever hits warm reads. Intended to run once,
    /// off the main thread, while a loading screen is shown — safe to call
    /// from any thread. `onProgress` is called in order, periodically (not
    /// every iteration), and always ends at `completed == total`.
    public func prewarm(onProgress: @Sendable (PrewarmProgress) -> Void = { _ in }) {
        let allShips = ships()
        // Ship sprites dominate (two decodes per hull); outfits and governments
        // are one bulk decode apiece. Counting all three against a single total
        // is what lets `fraction` rise monotonically across the whole run
        // instead of restarting per phase.
        let total = allShips.count + 2

        onProgress(PrewarmProgress(phase: "Decoding ship sprites", completed: 0, total: total))

        // Hull + engine-glow decodes are independent and CPU-bound — exactly what
        // `concurrentPerform` is for. The decode runs off the cache lock (see
        // `decodedRLE`), so this scales across cores instead of queueing on a
        // mutex. A tiny lock guards only the shared progress counter.
        //
        // We deliberately do NOT prewarm planet/weapon/asteroid art here: that's
        // galaxy-wide and would balloon resident memory on mobile (see the OOM
        // notes). Those stay lazy — decoded once on first sight, then served warm
        // from RAM and, across launches, from the disk cache.
        if !allShips.isEmpty {
            let progressLock = NSLock()
            var completed = 0
            DispatchQueue.concurrentPerform(iterations: allShips.count) { i in
                let id = allShips[i].id
                _ = shipSprite(id)
                _ = engineGlowSprite(id)
                progressLock.lock()
                completed += 1
                let done = completed
                progressLock.unlock()
                // Report every 8 hulls (and on the last) — enough to keep the bar
                // moving without flooding the main actor with hops.
                if done % 8 == 0 || done == allShips.count {
                    onProgress(PrewarmProgress(phase: "Decoding ship sprites", completed: done, total: total))
                }
            }
        }

        onProgress(PrewarmProgress(phase: "Decoding outfits", completed: allShips.count, total: total))
        _ = outfits()
        onProgress(PrewarmProgress(phase: "Decoding governments", completed: allShips.count + 1, total: total))
        _ = govts()
        onProgress(PrewarmProgress(phase: "Ready", completed: total, total: total))
    }
}

/// One ordered progress report from `NovaGame.prewarm`. `completed`/`total`
/// span the entire prewarm, not the current `phase`, so a progress bar driven
/// by `fraction` never jumps backwards when the phase changes.
public struct PrewarmProgress: Sendable, Equatable {
    /// What's being decoded right now, e.g. "Decoding ship sprites".
    public let phase: String
    public let completed: Int
    public let total: Int

    public init(phase: String, completed: Int, total: Int) {
        self.phase = phase
        self.completed = completed
        self.total = total
    }

    public var fraction: Double {
        total > 0 ? Double(completed) / Double(total) : 0
    }
}
