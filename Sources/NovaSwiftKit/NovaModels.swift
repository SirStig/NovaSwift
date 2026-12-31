import Foundation

// Big-endian offsets cross-checked with NovaJS `novaparse` and the Nova Bible.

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

@inline(__always) private func i32(_ d: Data, _ off: Int) -> Int {
    Int(Int32(bitPattern: u32(d, off)))
}

/// `QB64`: one 8-byte value.
@inline(__always) private func u64(_ d: Data, _ off: Int) -> UInt64 {
    guard off >= 0, off + 8 <= d.count else { return 0 }
    let b = d.startIndex + off
    var v: UInt64 = 0
    for i in 0..<8 { v = (v << 8) | UInt64(d[b + i]) }
    return v
}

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
// 192-byte `shän` layout verified against ResForge's Shan Editor and real data.

/// Sprite space from hull centre, +y = nose; `z` is draw-order depth.
public struct ShanExitPoint {
    public let x: Int
    public let y: Int
    public let z: Int
}

public struct ShanRes {
    public let id: Int
    public let baseSpriteID: Int   // → rlëD id directly (spïn indirection is a fallback; see NovaGame.shipSpriteData)
    /// @2/@14/@24/@32/@40/@66; only used when the sprite id is a PICT sheet.
    public let baseMaskID: Int
    public let altMaskID: Int
    public let engineMaskID: Int
    public let lightMaskID: Int
    public let weaponGlowMaskID: Int
    public let shieldMaskID: Int
    public let baseSetCount: Int   // number of animation *sets* (banking/lit variants), NOT headings; hulls rotate through 36 headings
    public let baseWidth: Int
    public let baseHeight: Int
    /// Additive; <= 0 = none.
    public let engineSpriteID: Int
    public let engineWidth: Int
    public let engineHeight: Int
    /// @30/@34/@36; <= 0 = none.
    public let lightSpriteID: Int
    public let lightWidth: Int
    public let lightHeight: Int
    /// @38/@42/@44; <= 0 = none.
    public let weaponGlowSpriteID: Int
    public let weaponGlowWidth: Int
    public let weaponGlowHeight: Int
    /// @64/@68/@70; <= 0 = none.
    public let shieldSpriteID: Int
    public let shieldWidth: Int
    public let shieldHeight: Int
    /// @12/@16/@18/@20: id, set count, w, h.
    public let altSpriteID: Int
    /// `AltSetCount`, cycled at `animDelay`.
    public let altSetCount: Int
    public let altWidth: Int
    public let altHeight: Int
    public let baseTransparency: Int

    public var baseOpacity: Double { 1.0 - Double(baseTransparency) / 32.0 }
    public var hasAltLayer: Bool { altSpriteID > 0 && altSetCount > 0 }
    /// @52. Frame = `set*framesPerSet + heading`.
    public let framesPerSet: Int
    /// @46. Banking, folding, keyCarried and animation are exclusive.
    public let extraFrameFlags: Int
    public let animDelay: Int
    public let weapDecay: Int
    /// @54, A-D @56-@62. Mode 1 square, 2 triangle, 3 random; 0/-1 steady.
    public let blinkMode: Int
    public let blinkValues: (a: Int, b: Int, c: Int, d: Int)

    /// First matching flag wins; banking+folding is treated as banking.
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
    /// Sprite slot [2] of `Ship_UpdateVisualState` (base, engine, lights, weapon, alt, shield).
    public var hidesLightsWhenDisabled: Bool { extraFrameFlags & 0x0040 != 0 }
    /// ALT keeps its last frame rather than hiding.
    public var freezesAltWhenDisabled: Bool { extraFrameFlags & 0x0020 != 0 }
    /// Only with animation mode 0x0008.
    public var pausesAnimationWhenDisabled: Bool { extraFrameFlags & 0x0010 != 0 }
    /// Unused slots repeat a placeholder; check `ShipRes` gun/turret counts.
    public let gunPoints: [ShanExitPoint]
    public let turretPoints: [ShanExitPoint]
    public let guidedPoints: [ShanExitPoint]
    public let beamPoints: [ShanExitPoint]
    /// @136-142, percent. `upCompress` when facing screen-up; 0 = 100.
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
        // `shän` TMPL #517.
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
        // The loader caps mode 2's C and mode 3's B at 31 (0x004b4ee0, C-3).
        let blinkB = i16(d, 58), blinkC = i16(d, 60)
        blinkValues = (a: i16(d, 56), b: blinkMode == 3 ? min(blinkB, 31) : blinkB,
                       c: blinkMode == 2 ? min(blinkC, 31) : blinkC, d: i16(d, 62))

        func points(xBase: Int, yBase: Int, zBase: Int) -> [ShanExitPoint] {
            (0..<4).map { i in
                ShanExitPoint(x: i16(d, xBase + i * 2), y: i16(d, yBase + i * 2), z: i16(d, zBase + i * 2))
            }
        }
        // On disk: x then y per kind @72, compress @136, z @144.
        gunPoints = points(xBase: 72, yBase: 80, zBase: 144)
        turretPoints = points(xBase: 88, yBase: 96, zBase: 152)
        guidedPoints = points(xBase: 104, yBase: 112, zBase: 160)
        beamPoints = points(xBase: 120, yBase: 128, zBase: 168)
        // <= 0 means unset.
        func comp(_ off: Int) -> Int { let v = i16(d, off); return v <= 0 ? 100 : v }
        upCompress = (x: comp(136), y: comp(138))
        downCompress = (x: comp(140), y: comp(142))
    }
}

// MARK: shïp — ship type & stats
// Per novaparse `ShipResource.ts`. Its "energy" (@10/@94) is Fuel: 100 = one jump, also burned by afterburners.

public struct ShipRes {
    public let id: Int
    public let name: String

    public let cargoSpace: Int      // @0  base cargo hold, tons (always non-negative — see `blocksMassExpansion`)
    /// @0: a negative `Holds` only blocks mass expansions; `cargoSpace` is the magnitude.
    public let blocksMassExpansion: Bool  // @0  sign bit of Holds
    public let freeMass: Int        // @12 free mass available for outfits, tons
    public let mass: Int            // @62 hull mass (inertia / scan)

    public let shield: Int          // @2  max shield
    public let shieldRecharge: Int  // @16 shield regen stat (→ pts/sec via ×FPS/1000)
    public let armor: Int           // @14 max armor
    public let armorRecharge: Int   // @54 armor regen stat (0 for most hulls)
    public let breakupExplosionBoomID: Int?  // @56
    public let finalExplosionBoomID: Int?    // @58

    public let acceleration: Int    // @4
    public let speed: Int           // @6  max speed
    public let turnRate: Int        // @8

    public let fuelCapacity: Int    // @10 fuel units (100 = one jump)
    public let fuelRegen: Int       // @94 fuel regen stat (frames per unit; 0 = none)

    public let maxGuns: Int         // @42
    public let maxTurrets: Int      // @44

    public let techLevel: Int       // @46
    /// `DispWeight` @60, highest first.
    public let displayWeight: Int
    /// A 4-byte `DLNG` at @48, not the word at @50.
    public let cost: Int            // @48 DLNG (4 bytes)
    public let deathDelay: Int      // @52
    public let length: Int          // @64
    public let crew: Int            // @68
    public let podCount: Int        // @76 escape pods

    public let inherentAI: Int      // @66
    public let strength: Int        // @70
    /// @72: -1 none; 128-383 combat and attributes; 1128-1383 attributes govt value-1000; 2128-2383 combat govt value-2000.
    public let inherentGovt: Int    // @72
    public var inherentCombatGovt: Int {
        switch inherentGovt {
        case 128...383:   return inherentGovt
        case 2128...2383: return inherentGovt - 2000
        default:          return -1
        }
    }
    /// Voice, jamming, status interface; -1 for the combat-only range.
    public var inherentAttributesGovt: Int {
        switch inherentGovt {
        case 128...383:   return inherentGovt
        case 1128...1383: return inherentGovt - 1000
        default:          return -1
        }
    }
    public let flags: UInt16        // @74
    public var showArmorOnTargetDisplay: Bool { flags & 0x0100 != 0 }
    public var hidesShieldArmorOnStatusDisplay: Bool { flags & 0x0200 != 0 }
    /// Percent, clamped 1...50 by the loader (0x004bd3c0).
    public let skillVar: Int        // @96
    public let flags2: UInt16       // @98
    public var fleeWhenOutOfAmmo: Bool { flags2 & 0x0080 != 0 }
    /// Flags2 0x0040; `oütf` ModType 38 grants the same.
    public var inertialess: Bool { flags2 & 0x0040 != 0 }
    /// @874: 100 = 1 ion point per 1/30 s.
    public let deionize: Int        // @874
    /// Per 1/30 s tick; <= 0 reads as 1.0.
    public var deionizePerTick: Double { deionize > 0 ? Double(deionize) * 0.01 : 1.0 }
    public let ionizeMax: Int       // @876

    /// @878; < 128 unset. Gates `wëap.Flags2` 0x0080 and the `shän` keyCarried set.
    public let keyCarriedShipID: Int
    public var hasKeyCarriedShip: Bool { keyCarriedShipID >= 128 }

    public let weapons: [(id: Int, count: Int, ammo: Int)]
    public let outfits: [(id: Int, count: Int)]

    // Mission/story-gated availability (Nova Bible; offsets verified against
    // ResForge's `shïp` TMPL — see docs/reverse-engineering/DATA_FORMAT.md). Distinct from
    // `techLevel`, which fully hides a hull; these default to "shown, greyed,
    // unpurchasable" (see `Flags3` 0x0100/0x0200 below). Unlike outfits, ships
    // have no documented `RequireGovt` — the Bible's shïp section never
    // mentions govt-scoped requirements, so `require` applies everywhere.
    public let contribute: UInt64   // @100 bits this hull contributes toward outfits'/ships' Require
    public let availBits: String    // @108 NCB control-bit test expression gating purchase
    /// @363, 255-byte NCB test; false keeps the hull out of düde spawns.
    public let appearOn: String
    /// @618, 256-byte NCB set.
    public let onPurchase: String
    /// @976, 255-byte NCB set.
    public let onCapture: String
    /// @1231, 255-byte NCB set, run on sale or trade-in.
    public let onRetire: String
    /// +0x62e, 128 bytes: name used by the christening prompt; may be empty.
    public let longName: String
    public let require: UInt64      // @896 bits that must be met (via owned outfits/current ship) to buy
    public let subtitle: String     // @1766, 64-byte NUL-terminated field
    public let flags3: UInt16       // @1830  0x0100 hide-if-unavailable · 0x0200 hide-if-require-unmet
    public let buyRandom: Int
    /// "The percent chance that a ship of this type will be available for
    /// hire in the bar on a given day. A HireRandom of 0 means this ship
    /// will never be made available for hire" (Bible). @906, `DWRD`, clamped
    /// 0...100. Same
    /// zero-means-never semantics as `buyRandom`; offset confirmed against a
    /// 284-ship sweep. Restock
    /// gating (day-seeded roll) is implemented for `buyRandom` in
    /// `NovaEconomy.swift`'s `onOfferToday` — a bar-hiring equivalent that
    /// consumes this field is not wired up here.
    public let hireRandom: Int
    /// @1842: -1 auto, 0 fighter, 1 medium, 2 warship, 3 freighter.
    public let escortCategory: Int
    /// 0x004bd3c0: non-0...3 is inferred: freighter if InherentAI < 3, else by mass < 50 / < 200.
    public var escortClass: Int {
        if (0...3).contains(escortCategory) { return escortCategory }
        if inherentAI < 3 { return 3 }
        return mass < 50 ? 0 : mass < 200 ? 1 : 2
    }
    public let escortUpgradesTo: Int
    public let escortUpgradeCost: Int
    /// @1838; <= 0 means 10% of Cost (applied by the consumer).
    public let escortSellValue: Int

    //
    // EV Nova charges a flat fee to hire an escort at a bar PLUS a recurring
    // daily fee while you keep it (captured/mission escorts are free). Neither
    // number is a resource field — both are engine-hardcoded and undocumented in
    // the Bible. The one confirmed relationship is that the daily fee is ~10% of
    // the hire price (community-documented). The hire↔Cost ratio is a chosen
    // constant: 10% of Cost, which keeps hiring well below buying (so capturing
    // stays the better play, per the wiki) and matches the lone community data
    // point.

    public var escortHireFee: Int { max(1, cost / 10) }
    /// No floor (0x004232d0, EC-20); captured and mission escorts pay nothing.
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

        // 4 slots at @18/@26/@34 plus 4 more from @1742.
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

        // 4 slots at @78/@86 plus 4 at @880/@888.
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

    public var hidesWhenLocked: Bool { flags3 & 0x0100 != 0 || flags3 & 0x0200 != 0 }
    public var hidesWhenUnavailable: Bool { flags3 & 0x0100 != 0 }
    public var hidesWhenRequireUnmet: Bool { flags3 & 0x0200 != 0 }
    public var suppressesLaterSameWeight: Bool { flags3 & 0x4000 != 0 }
    /// The original never tests this bit (FL-19).
    public var ignoresGravity: Bool { flags3 & 0x0010 != 0 }
    /// Also read for gravity shielding (0x0046e120 / 0x0046e210).
    public var ignoresDeadlyStellars: Bool { flags3 & 0x0020 != 0 }

    // Bits the original reads but no NovaSwift system consumes yet (LD-01);
    // see ENGINE_RULES.md for the items that will.

    /// Rolled at spawn against combat rating (0x0046b260).
    public var aiAfterburnerByRating: Bool { flags & 0x0020 != 0 }
    public var aiAlwaysAfterburner: Bool { flags & 0x0040 != 0 }
    public var turretBlindFront: Bool { flags & 0x1000 != 0 }
    public var turretBlindSides: Bool { flags & 0x2000 != 0 }
    public var turretBlindRear: Bool { flags & 0x4000 != 0 }
    public var swarms: Bool { flags2 & 0x0001 != 0 }
    public var keepsStandoffDistance: Bool { flags2 & 0x0002 != 0 }
    public var untargetable: Bool { flags2 & 0x0004 != 0 }
    public var cloaksOnReload: Bool { flags2 & 0x0100 != 0 }
    public var cloaksWhenFleeing: Bool { flags2 & 0x0200 != 0 }
    public var cloaksWhenDeparting: Bool { flags2 & 0x0400 != 0 }
    public var cloaksWhenIdle: Bool { flags2 & 0x0800 != 0 }
    public var cloaksUntilClose: Bool { flags2 & 0x1000 != 0 }
    public var cloaksWhenDocking: Bool { flags2 & 0x2000 != 0 }
    public var recloaksWhenAttacked: Bool { flags2 & 0x4000 != 0 }
    public var destroysAsteroids: Bool { flags3 & 0x0001 != 0 }
    public var scoopsAsteroidDebris: Bool { flags3 & 0x0002 != 0 }
}

// MARK: sÿst — star system (map position, hyperspace links, stellar objects)

/// Only x, y, w, h (four int16) of the 534 bytes are used, in `sÿst` coordinates. PICT block `9500 + 7·index`, largest zoom at `9502 + 7·index`.
public struct NebuRes {
    public let id: Int
    public let name: String
    public let x: Int
    public let y: Int
    public let width: Int
    public let height: Int
    /// @8, NCB test; empty = always.
    public let activeOn: String
    /// @263 (OS-14).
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
    /// Negative id = `flët` -id.
    public let spawns: [(id: Int, prob: Int)]
    public let averageShips: Int
    public let government: Int
    public let asteroidCount: Int
    /// @104: STR# 1000 index; -1 = none.
    public let message: Int
    /// @110: përs guaranteed in this system.
    public let pinnedPersons: [Int]
    /// `%Prob` @126 (AI-11).
    public let persons: [(id: Int, chance: Int)]
    /// @108: 0...100.
    public let interference: Int
    /// @146: 0-100; negative = no murk and no starfield.
    public let murk: Int
    /// @142, 0x00RRGGBB.
    public let backgroundColor: NovaColor
    public let asteroidTypeIDs: [Int]
    /// Reactive reinforcement fleet: `flët` id to summon as backup when
    /// allies are outmatched (Bible's `ReinfFleet`). @406, `RSID`. -1 = none.
    /// Distinct from `spawns`/`fleetSpawns` (ambient background traffic) —
    /// No reactive summon
    /// mechanism consumes this yet; only `gövt.MaxOdds`-driven pre-fight
    /// gating exists today (`AIBrain.favorableOdds`).
    public let reinforcementFleet: Int
    public let reinforcementDelay: Int
    public let reinforcementRegen: Int
    /// @150, 256-byte NCB test; false hides the system and blocks entry.
    public let visibility: String

    public var dudeSpawns: [(dudeID: Int, prob: Int)] {
        spawns.filter { $0.id >= 128 }.map { (dudeID: $0.id, prob: $0.prob) }
    }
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
        // ids @68, probs @84, average ships @100, government @102.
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
        if d.count >= 146 {
            let cb = d.startIndex + 142
            backgroundColor = NovaColor(r: d[cb + 1], g: d[cb + 2], b: d[cb + 3])
        } else {
            backgroundColor = NovaColor(r: 0, g: 0, b: 0)
        }
        murk = i16(d, 146)
        // @148 bits 0-7 = röid 136-143; @149 = 128-135.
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

/// TMPL #516.
public struct RoidRes {
    public let id: Int
    public let name: String
    public let strength: Int
    /// 100 = 30 fps over 36 frames.
    public let spinRate: Int
    public let yieldType: Int
    public let yieldQty: Int
    public let partCount: Int
    public let partColor: NovaColor
    /// Random pick per fragment if both set.
    public let fragType1: Int
    public let fragType2: Int
    public let fragCount: Int
    public let explodeType: Int
    public let mass: Int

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
    /// @4, 0...63; landing art falls back to PICT `10000 + it` (0x0048e970).
    public let graphicRaw: Int
    public let ambientSoundID: Int?
    /// `Flags2` @32, a word (not u32@30, which overlaps `DefCount`). 0x0001 first frame between, 0x0002 random, 0x0010 loop sound, 0x0020 dominated, 0x0040 destroyed, 0x0080 animate when destroyed, 0x0100 deadly, 0x0200 fire when provoked, 0x0400 buys any outfit, 0x1000 hypergate, 0x2000 wormhole.
    public let flags2: UInt32
    /// @38: linked gate `spöb` ids; a wormhole with all -1 links randomly.
    public let hyperLinks: [Int]
    /// OS-06: `FUN_0046ebb0` counts slots 0…2047; a wormhole draws over the raw slots.
    public let hyperLinkSlots: [Int]
    public var validHyperLinkSlots: [Int] { hyperLinkSlots.filter { (128...2175).contains($0) } }

    // MARK: Domination / Demand Tribute (Nova Bible; offsets verified against
    // TMPL #520 + real data).

    /// @10, per day; <= 0 = `1000 × TechLevel`.
    public let tribute: Int
    /// @28; < 128 = none, so it can't be conquered by combat.
    public let defenseDude: Int
    /// @30: > 1000 means waves: last digit per wave, the rest minus 1 from the first digit is the total (`1082` → 8, 2 per wave).
    public let defenseCountRaw: Int

    public let onDominate: String
    public let onRelease: String
    public let onDestroy: String
    /// @837, NCB set; run on mission `U` op.
    public let onRegen: String
    /// @576; <= 0 = no wreck.
    public let destroyedGraphicRaw: Int
    /// @570; < 128 = unarmed.
    public let defenseWeaponRaw: Int
    public let strength: Int
    public let landingFee: Int
    /// @568: positive pulls, negative pushes.
    public let gravity: Int
    /// @578, days; nil = never (-1 on disk).
    public let regenerationDays: Int?
    /// @580: -1 none, 0...63 bööm, 1000...1063 bööm plus sparks.
    public let explosionRaw: Int
    public let animationDelay: Int
    /// @36: frame 0 hold multiplier.
    public let frame0Bias: Int

    public var explosionBoomID: Int? { boomID(raw: explosionRaw >= 1000 ? explosionRaw - 1000 : explosionRaw) }
    public var explosionHasSparks: Bool { explosionRaw >= 1000 }
    public var startsDestroyed: Bool { flags2 & 0x0040 != 0 }
    public var buysAnyOutfit: Bool { flags2 & 0x0400 != 0 }
    public var loopsAmbientSound: Bool { flags2 & 0x0010 != 0 }
    public var showsFirstFrameBetween: Bool { flags2 & 0x0001 != 0 }
    public var picksFramesRandomly: Bool { flags2 & 0x0002 != 0 }
    public var animatesOnlyWhenDestroyed: Bool { flags2 & 0x0080 != 0 }
    public var isAnimated: Bool { animationDelay > 0 }
    public func hasRegenerated(destroyedDayCount: Int, nowDayCount: Int) -> Bool {
        guard let days = regenerationDays, days >= 0 else { return false }
        return nowDayCount - destroyedDayCount >= days
    }
    public var destroyedGraphicSpinID: Int? {
        guard destroyedGraphicRaw > 0 else { return nil }
        return destroyedGraphicRaw + 1000
    }
    public var landableOnlyWhenDestroyed: Bool { flags & 0x0080 != 0 }

    public var defenseTotal: Int {
        guard defenseCountRaw > 0 else { return 0 }
        guard defenseCountRaw > 1000 else { return defenseCountRaw }  // small count = launched at once
        // e.g. 7006 → lead 700 → 600.
        let lead = defenseCountRaw / 10
        let places = Int(pow(10.0, Double(String(lead).count - 1)))
        return lead - places
    }
    /// Counts <= 1000 launch all at once.
    public var defenseWaveSize: Int {
        guard defenseCountRaw > 1000 else { return max(1, defenseTotal) }
        return max(1, defenseCountRaw % 10)
    }
    public var hasDefenseFleet: Bool { defenseDude >= 128 && defenseTotal > 0 }
    public var defenseWeaponID: Int? { defenseWeaponRaw >= 128 ? defenseWeaponRaw : nil }
    public var firesWeaponOnlyWhenProvoked: Bool { flags2 & 0x0200 != 0 }
    public var isInvulnerable: Bool { strength <= 0 }
    public var startsDominated: Bool { flags2 & 0x0020 != 0 }
    public var dailyTributeAmount: Int { tribute >= 1 ? tribute : max(0, 1000 * techLevel) }

    /// @22: -32767 always land, negative/positive = legal record threshold, 32767 never. Stock hypergates use 32767, so gates use the normal clearance ladder (EC-04).
    public let minStatus: Int

    /// For gates `CustSndID` @26 is the exit angle; out of range = random (nil).
    public let gateEmergeAngle: Double?

    public var isHypergate: Bool { flags2 & 0x1000 != 0 }
    public var isWormhole: Bool { flags2 & 0x2000 != 0 }
    public var isGate: Bool { isHypergate || isWormhole }
    public var isDeadly: Bool { flags2 & 0x0100 != 0 }

    /// Gates are landable even when flagged station/uninhabited.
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
        // @26 is ambient sound on ordinary stellars, emerge angle on gates.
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


/// Shared by copies of a `NovaGame`, hence a class.
private final class NovaGameCache {
    let lock = NSLock()
    var ships: [ShipRes]?
    var outfits: [OutfRes]?
    var govts: [GovtRes]?
    /// Keyed by `rlëD` id; nil = known missing or undecodable.
    var rleSheets: [Int: SpriteSheet?] = [:]
    var rleMasks: [Int: SpriteMaskSet?] = [:]
    var pictSheets: [String: SpriteSheet?] = [:]
    var spobSystemIndex: [Int: Int]?
    /// Links closed in both directions.
    var systemNeighborIndex: [Int: [Int]]?
    var reputationMap: ReputationMap?
    var weaponOutfitIndex: (installs: [Int: Int], ammo: [Int: Int])?
    var diskCache: SpriteDiskCache?
    var memo: [String: Any] = [:]
}

public struct NovaGame {
    public let resources: ResourceCollection
    /// `EVNova.ini` `[STR# id] S<n>` overrides, consulted before every STR# lookup.
    public var iniStringOverrides: [Int: [Int: String]] = [:]
    private let cache = NovaGameCache()
    public init(_ resources: ResourceCollection, spriteCache: SpriteDiskCache? = nil) {
        self.resources = resources
        cache.diskCache = spriteCache
    }

    /// Decodes outside the lock so prewarm threads run in parallel; a duplicate decode is harmless.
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
            // Plug-in may ship only the 8-bit sheet.
            sheet = try? RLE8.decode(data)
            if let sheet { disk?.store(rleID, sheet) }
        }

        cache.lock.lock()
        cache.rleSheets[rleID] = .some(sheet)
        cache.lock.unlock()
        return sheet
    }

    /// `flushSpriteSheets` leaves masks alone (WP-17).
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

    public func shipCollisionMask(_ shipID: Int) -> SpriteMaskSet? {
        guard let shan = shan(shipID) else { return nil }
        if resources.resource(NovaType.rleD, shan.baseSpriteID) != nil
            || resources.resource(NovaType.rle8, shan.baseSpriteID) != nil {
            return collisionMask(rleID: shan.baseSpriteID)
        }
        return shipSprite(shipID).map(PICTSpriteSheet.masks(of:))
    }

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

    public func weaponCollisionMask(spinID: Int) -> SpriteMaskSet? {
        guard let spin = spin(spinID) else { return nil }
        if resources.resource(NovaType.rleD, spin.spriteID) != nil {
            return collisionMask(rleID: spin.spriteID)
        }
        return spinSheet(spinID).map(PICTSpriteSheet.masks(of:))
    }

    /// Frees all decoded sheets (largest RAM user); returns the count.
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
    public func nebulaImageID(index: Int) -> Int { 9502 + 7 * index }
    public func spob(_ id: Int) -> SpobRes? { resources.resource(NovaType.spob, id).map(SpobRes.init) }
    public func spobs() -> [SpobRes] { resources.resources(of: NovaType.spob).map(SpobRes.init) }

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

    /// 0x00448090 step 3: walking ascending, a visible unclaimed system claims its twin group and unowned stellars. Fallback: first system listing it (0x0046e790).
    public func systemContaining(spob spobID: Int, hidden: Set<Int>) -> Int? {
        let groups = reputationMap().groups
        var claimed = Set<Int>()
        for row in ownerTable() where !hidden.contains(row.id) && !claimed.contains(row.id) {
            for member in groups[row.id] ?? [row.id] { claimed.insert(member) }
            if row.spobs.contains(spobID) { return row.id }
        }
        return systemContaining(spob: spobID)
    }

    /// 0x0046b920: lowest id first, even if `systemID` is visible.
    public func visibleTwin(of systemID: Int, hidden: Set<Int>) -> Int? {
        (reputationMap().groups[systemID] ?? [systemID]).first { !hidden.contains($0) }
    }

    private func ownerTable() -> [(id: Int, spobs: [Int])] {
        memo("NovaGame.ownerTable") {
            systems().sorted { $0.id < $1.id }.map { (id: $0.id, spobs: $0.spobs) }
        }
    }

    public func visibilityGatedSystems() -> [(id: Int, test: String)] {
        memo("NovaGame.visibilityGatedSystems") {
            systems().filter { !$0.visibility.isEmpty }.sorted { $0.id < $1.id }.map { (id: $0.id, test: $0.visibility) }
        }
    }

    public func memo<T>(_ key: String, _ build: () -> T) -> T {
        cache.lock.lock()
        if let hit = cache.memo[key] as? T { cache.lock.unlock(); return hit }
        cache.lock.unlock()
        let value = build()
        cache.lock.lock(); cache.memo[key] = value; cache.lock.unlock()
        return value
    }

    /// Use instead of `SystRes.links` for jumps, routes and map lines: data often declares one end only (49 of 1812, e.g. New Ireland variants). Sorted.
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

    /// Follows declared links one way, unlike `systemNeighbors` (EC-02).
    public func reputationMap() -> ReputationMap {
        cache.lock.lock(); defer { cache.lock.unlock() }
        if let map = cache.reputationMap { return map }
        let map = ReputationMap(systems: resources.resources(of: NovaType.syst).map(SystRes.init).map {
            ReputationMap.System(id: $0.id, govt: $0.government, x: $0.x, y: $0.y, links: $0.links)
        })
        cache.reputationMap = map
        return map
    }

    /// ModType 1, lowest id wins. Stock `WeapType` belongs to the buyer and must become owned outfits; nil keeps the weapon on the hull.
    public func outfitInstalling(weapon weaponID: Int) -> Int? {
        weaponOutfitIndex().installs[weaponID]
    }

    /// ModType 3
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

    /// Deduped by destination system; hidden systems resolve visible-first (0x0046e790).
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

    /// 0x00456ca0 (OS-06)
    public enum WormholeOutcome: Equatable, Sendable {
        case unusable
        case stayPut
        case exit(gateSpobID: Int, systemID: Int)
    }

    /// `rand(n)` is 0..<n. Linked (`FUN_0046ebb0`): needs one visible destination, then `rand(8)` over raw slots until one has a system (may be hidden or not a gate). Link-less: needs another visible link-less wormhole, then redraw `rand(0x800)` until any available wormhole elsewhere; stay put unless it is link-less and visible.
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

    public func character(_ id: Int) -> CharRes? { resources.resource(NovaType.char, id).map(CharRes.init) }
    public func characters() -> [CharRes] { resources.resources(of: NovaType.char).map(CharRes.init) }
    /// "."-prefixed scenarios are hidden unless none are visible.
    public func selectableScenarios() -> [CharRes] {
        let all = characters().sorted { ($0.isDefault ? 0 : 1, $0.id) < ($1.isDefault ? 0 : 1, $1.id) }
        let visible = all.filter { !$0.isHidden }
        return visible.isEmpty ? all : visible
    }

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
    /// 0x00467cf0: `STR ` message+999, else `STR# 1000` entry `message` (1-based).
    public func systemMessageText(_ message: Int) -> String? {
        guard message > 0 else { return nil }
        let text = singleString(message + 999) ?? stringList(1000).flatMap { list in
            message <= list.strings.count ? list.strings[message - 1] : nil
        }
        guard let text, !text.isEmpty else { return nil }
        return text
    }
    /// Resolves `{bXXX}`/`{G}`/`{P}` conditionals here so callers don't.
    public func descText(_ id: Int, context: NovaTextContext = .init()) -> String {
        guard let raw = desc(id)?.text else { return "" }
        let text = NovaDescFormatter.render(raw, context: context)
        // Any `l33t` resource enables the easter egg (0x004c6d50).
        if !resources.resources(of: FourCharCode("l33t")!).isEmpty {
            return NovaDescFormatter.leetSpeak(text) { Int.random(in: 0..<3) }
        }
        return text
    }

    /// Ship shän ids name an `rlëD` directly; spïn is only a fallback.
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

    /// 0x00462390: the sprite's own frame size. `shän` sizes only slice PICT sheets and may be 0.
    public func shipFrameSize(_ shipID: Int) -> (width: Int, height: Int)? {
        guard let shan = shan(shipID) else { return nil }
        if let rle = resources.resource(NovaType.rleD, shan.baseSpriteID)
            ?? resources.resource(NovaType.rle8, shan.baseSpriteID), rle.data.count >= 4 {
            return (i16(rle.data, 0), i16(rle.data, 2))
        }
        return (shan.baseWidth, shan.baseHeight)
    }

    /// `Resource_LoadPixPat`
    public func pixPatSheet(_ id: Int) -> SpriteSheet? {
        guard let data = (resources.resource(NovaType.ppat, id) ?? resources.resource(NovaType.ppatAlt, id))?.data
        else { return nil }
        return try? PixPat.decode(data)
    }

    /// `rlëD`, else PICT + mask grid (0x00474ab0); `frameCount` 0 derives it from PICT size.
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
        // The exe's same-image mask path (0x00479250) is a failing stub.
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

    public func spinSheet(_ spinID: Int) -> SpriteSheet? {
        guard let spin = spin(spinID) else { return nil }
        return spriteSheet(spriteID: spin.spriteID, maskID: spin.maskID,
                           frameWidth: spin.tileWidth, frameHeight: spin.tileHeight, frameCount: 0)
    }

    /// 0x004b4ee0: FramesPer × base sets for PICT sheets.
    public func shipSprite(_ shipID: Int) -> SpriteSheet? {
        guard let shan = shan(shipID) else { return nil }
        return spriteSheet(spriteID: shan.baseSpriteID, maskID: shan.baseMaskID,
                           frameWidth: shan.baseWidth, frameHeight: shan.baseHeight,
                           frameCount: shan.framesPerSet * max(1, shan.baseSetCount))
    }

    public func engineGlowSprite(_ shipID: Int) -> SpriteSheet? {
        guard let shan = shan(shipID), shan.engineSpriteID > 0 else { return nil }
        return spriteSheet(spriteID: shan.engineSpriteID, maskID: shan.engineMaskID,
                           frameWidth: shan.engineWidth, frameHeight: shan.engineHeight,
                           frameCount: shan.framesPerSet * max(1, shan.baseSetCount))
    }

    /// PICT shield sheets take their frame count from the picture size.
    public func shieldSprite(_ shipID: Int) -> SpriteSheet? {
        guard let shan = shan(shipID), shan.shieldSpriteID > 0 else { return nil }
        return spriteSheet(spriteID: shan.shieldSpriteID, maskID: shan.shieldMaskID,
                           frameWidth: shan.shieldWidth, frameHeight: shan.shieldHeight, frameCount: 0)
    }

    public func lightSprite(_ shipID: Int) -> SpriteSheet? {
        guard let shan = shan(shipID), shan.lightSpriteID > 0 else { return nil }
        return spriteSheet(spriteID: shan.lightSpriteID, maskID: shan.lightMaskID,
                           frameWidth: shan.lightWidth, frameHeight: shan.lightHeight,
                           frameCount: shan.framesPerSet * max(1, shan.baseSetCount))
    }

    public func weaponGlowSprite(_ shipID: Int) -> SpriteSheet? {
        guard let shan = shan(shipID), shan.weaponGlowSpriteID > 0 else { return nil }
        return spriteSheet(spriteID: shan.weaponGlowSpriteID, maskID: shan.weaponGlowMaskID,
                           frameWidth: shan.weaponGlowWidth, frameHeight: shan.weaponGlowHeight,
                           frameCount: shan.framesPerSet * max(1, shan.baseSetCount))
    }

    public func altSprite(_ shipID: Int) -> SpriteSheet? {
        guard let shan = shan(shipID), shan.hasAltLayer else { return nil }
        return spriteSheet(spriteID: shan.altSpriteID, maskID: shan.altMaskID,
                           frameWidth: shan.altWidth, frameHeight: shan.altHeight,
                           frameCount: shan.framesPerSet * shan.altSetCount)
    }


    /// spïn Graphic + 1000 (0x004b0a30); no spïn, no sprite.
    public func spobSprite(_ spobID: Int) -> SpriteSheet? {
        guard let spob = spob(spobID) else { return nil }
        return spinSheet(spob.graphicSpinID)
    }

    public func spobDestroyedSprite(_ spobID: Int) -> SpriteSheet? {
        guard let spob = spob(spobID), let spinID = spob.destroyedGraphicSpinID else { return nil }
        return spinSheet(spinID)
    }

    /// Only through spïn (0x004ad960).
    public func weaponSprite(spinID: Int) -> SpriteSheet? {
        spinSheet(spinID)
    }

    /// `graphicSpinID` is already offset +400.
    public func boomSprite(_ boomID: Int) -> (sheet: SpriteSheet, animationRate: Int)? {
        guard let b = boom(boomID), let sheet = spinSheet(b.graphicSpinID) else { return nil }
        return (sheet, b.animationRate)
    }

    /// spïn = röid id + 672.
    public func asteroidSprite(_ roidID: Int) -> SpriteSheet? {
        spinSheet(roidID + 672)
    }

    public func starfieldSprite() -> SpriteSheet? {
        spinSheet(700)
    }

    public func startingSystem() -> SystRes? {
        systems().filter { !$0.spobs.isEmpty }.max { $0.spobs.count < $1.spobs.count }
    }

    public func stellarObjects(in systemID: Int) -> [(spob: SpobRes, sprite: SpriteSheet?)] {
        guard let system = system(systemID) else { return [] }
        return system.spobs.compactMap { id in
            guard let s = spob(id) else { return nil }
            return (s, spobSprite(id))
        }
    }


    public func soundIDs() -> [Int] { resources.resources(of: NovaType.snd).map(\.id) }

    public func soundName(_ id: Int) -> String? {
        guard let r = resources.resource(NovaType.snd, id), !r.name.isEmpty else { return nil }
        return r.name
    }

    public func sound(_ id: Int) -> NovaSound? {
        guard let r = resources.resource(NovaType.snd, id) else { return nil }
        return try? SndDecoder.decode(r.data)
    }


    /// Call off the main thread. Progress is ordered and ends at `completed == total`.
    public func prewarm(onProgress: @Sendable (PrewarmProgress) -> Void = { _ in }) {
        let allShips = ships()
        // One total across phases keeps `fraction` monotonic.
        let total = allShips.count + 2

        onProgress(PrewarmProgress(phase: "Decoding ship sprites", completed: 0, total: total))

        // Planet, weapon and asteroid art stays lazy to avoid OOM on mobile.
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

/// `completed`/`total` span the whole prewarm, not the phase.
public struct PrewarmProgress: Sendable, Equatable {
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
