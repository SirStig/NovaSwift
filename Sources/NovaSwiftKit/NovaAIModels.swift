import Foundation

// Typed decoders for the resources that drive EV Nova's NPC AI: governments
// (`gövt`), dudes (`düde`, an AI ship archetype), fleets (`flët`), and weapons
// (`wëap`). Field offsets are the on-disk big-endian byte layout, taken from the
// EV Nova / ResForge `TMPL` templates and **verified against the real game data**
// (e.g. `gövt` 128 "Federation": Comms Name at @52; `düde` 128 ship-probabilities
// sum to exactly 100). See docs/reverse-engineering/RESOURCE_FIELDS.md.

// MARK: Byte helpers (big-endian, bounds-safe)

@inline(__always) private func ai16(_ d: Data, _ off: Int) -> Int {
    guard off >= 0, off + 2 <= d.count else { return 0 }
    let base = d.startIndex + off
    let v = (Int(d[base]) << 8) | Int(d[base + 1])
    return v >= 0x8000 ? v - 0x10000 : v
}

@inline(__always) private func au16(_ d: Data, _ off: Int) -> UInt16 {
    guard off >= 0, off + 2 <= d.count else { return 0 }
    let base = d.startIndex + off
    return UInt16(d[base]) << 8 | UInt16(d[base + 1])
}

@inline(__always) private func ai32(_ d: Data, _ off: Int) -> Int {
    guard off >= 0, off + 4 <= d.count else { return 0 }
    let b = d.startIndex + off
    let v = (UInt32(d[b]) << 24) | (UInt32(d[b + 1]) << 16) | (UInt32(d[b + 2]) << 8) | UInt32(d[b + 3])
    return Int(Int32(bitPattern: v))
}

/// `QB64`: one 8-byte value, not two Int32s.
@inline(__always) private func au64(_ d: Data, _ off: Int) -> UInt64 {
    guard off >= 0, off + 8 <= d.count else { return 0 }
    let b = d.startIndex + off
    var v: UInt64 = 0
    for i in 0..<8 { v = (v << 8) | UInt64(d[b + i]) }
    return v
}

/// 0x00RRGGBB
@inline(__always) private func acolor(_ d: Data, _ off: Int) -> NovaColor {
    guard off >= 0, off + 4 <= d.count else { return NovaColor(r: 0, g: 0, b: 0) }
    let b = d.startIndex + off
    return NovaColor(r: d[b + 1], g: d[b + 2], b: d[b + 3])
}

@inline(__always) private func acstr(_ d: Data, _ off: Int, _ maxLen: Int) -> String {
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

@inline(__always) func boomID(raw: Int, base: Int = 128) -> Int? {
    guard raw != -1 else { return nil }
    return raw >= 1000 ? raw - 1000 + base : raw + base
}

// MARK: oütf — outfit (equipment sold at outfitters; modifies the ship)

/// ModType codes, from novaparse `OutfResource.ts`.
public enum OutfitModType: Int, Sendable {
    case none = 0
    case weapon = 1            // grants weapon (value = wëap id)
    case freeCargo = 2         // +cargo capacity (tons)
    case ammunition = 3        // +ammo for a weapon (value = wëap id)
    case shield = 4            // +max shield
    case shieldRecharge = 5    // +shield regen
    case armor = 6             // +max armor
    case acceleration = 7      // +acceleration
    case speed = 8             // +max speed
    case turnRate = 9          // +turn rate
    case escapePod = 11
    case fuelCapacity = 12     // +fuel capacity (novaparse "energy")
    case densityScanner = 13
    case iff = 14
    case afterburner = 15      // afterburner fuel cost (value = fuel/frame ×?)
    case map = 16
    case cloak = 17
    case fuelRegen = 18        // +fuel regen (novaparse "energyRecharge")
    case autoRefuel = 19
    case autoEject = 20
    case cleanRecord = 21
    case hyperspaceSpeed = 22
    case hyperspaceDist = 23
    case interference = 24
    case marines = 25
    case increaseMax = 27
    case murk = 28
    case armorRecharge = 29
    case cloakScanner = 30
    case miningScoop = 31
    case multiJump = 32
    case jam1 = 33, jam2 = 34, jam3 = 35, jam4 = 36
    case fastJump = 37
    case inertialDamper = 38
    case deionize = 39
    case ionCapacity = 40
    case gravityResist = 41
    case stellarResist = 42
    case paint = 43
    case reinforcementInhibitor = 44
    case maxGuns = 45
    case maxTurrets = 46
    case bomb = 47
    case iffScrambler = 48
    case repairSystem = 49
    case nonlethalBomb = 50
    case unknown = 1000

    public init(raw: Int) { self = OutfitModType(rawValue: raw) ?? .unknown }
}

public struct OutfRes {
    public let id: Int
    public let name: String
    public let displayWeight: Int   // @0  sort order in the outfitter
    public let mass: Int            // @2  tons of free mass this consumes
    public let techLevel: Int       // @4
    public let maxInstallable: Int  // @10 max the player may own (0 = unlimited)
    public let cost: Int            // @14 credits (int32)
    public let modifiers: [(type: OutfitModType, value: Int)]
    /// @6/@8. The original mounts weapons and loads ammo from this slot alone (0x00463260).
    public let firstSlot: (type: Int, value: Int)

    // Mission/story-gated availability (Nova Bible; offsets verified against
    // ResForge's `oütf` TMPL — see docs/reverse-engineering/DATA_FORMAT.md). Distinct from
    // `techLevel`, which fully hides an item; these instead default to
    // "shown, greyed, unpurchasable" (see `Flags` 0x0100/0x4000 below).
    public let flags: UInt16        // @12  0x0008 can't-sell · 0x0100/0x4000 hide-rules · 0x0800 sell-anywhere-ignore-reqs
    public let contribute: UInt64   // @30  bits this outfit contributes toward other items' Require
    public let require: UInt64      // @38  bits that must be met (via ship/outfit Contribute) to buy this
    public let availBits: String    // @46  NCB control-bit test expression gating purchase
    /// @1010. -1 = everywhere; 128-383 govt/allies, 1128+ plus independent, 2128+ all-but, 3128+ all-but plus independent.
    public let requireGovt: Int
    /// @1008, 0...100. The original never stocks a value below 1, unlike the Bible (0x0046a220).
    public let buyRandom: Int
    /// "The item's classification, used in the pêrs resource for items that
    /// are given out by non-player characters' ships" (Bible `ItemClass`).
    /// @1004. Confirmed against real `oütf` TMPL +
    /// raw data (offset `contribute@30`..`unused@1012` all re-derived and
    /// cross-checked there).
    public let itemClass: Int
    /// Outfit-level `ScanMask` (Bible): marks this outfit as contraband to
    /// any government whose own `gövt.ScanMask` shares a set bit. @1006.
    /// Distinct from `MissionRes.scanMask` (a different, mission-level
    /// field used for boarding/cargo-scan checks).
    public let scanMask: UInt16
    /// `OnPurchase` (Bible): "Control bit set expression... evaluated when the
    /// item is bought." An NCB *set* expression (same grammar as a mission's
    /// OnAccept), run as a side effect of a shop purchase — e.g. a permit that
    /// flips a story bit. @301, `n0FF` (255-byte NCB string). Empty = no effect.
    public let onPurchase: String
    /// @556
    public let onSell: String
    /// @811, 64 bytes; empty = resource name.
    public let outfitterName: String
    /// @875
    public let lowercaseName: String
    /// @939, 65 bytes.
    public let lowercasePlural: String

    public init(_ r: Resource) {
        id = r.id
        name = r.name.isEmpty ? "Outfit \(r.id)" : r.name
        let d = r.data
        displayWeight = ai16(d, 0)
        mass = ai16(d, 2)
        techLevel = ai16(d, 4)
        maxInstallable = ai16(d, 10)
        flags = au16(d, 12)
        cost = ai32(d, 14)
        // Slots at 6, 18, 22, 26: (Int16 type, Int16 value).
        var mods: [(OutfitModType, Int)] = []
        for pos in [6, 18, 22, 26] {
            let t = OutfitModType(raw: ai16(d, pos))
            guard t != .none, t != .unknown else { continue }
            mods.append((t, ai16(d, pos + 2)))
        }
        modifiers = mods
        firstSlot = (ai16(d, 6), ai16(d, 8))
        contribute = au64(d, 30)
        require = au64(d, 38)
        availBits = acstr(d, 46, 255)
        requireGovt = ai16(d, 1010)
        buyRandom = max(0, min(100, ai16(d, 1008)))
        itemClass = ai16(d, 1004)
        scanMask = au16(d, 1006)
        onPurchase = acstr(d, 301, 255)
        onSell = acstr(d, 556, 255)
        outfitterName = acstr(d, 811, 64)
        lowercaseName = acstr(d, 875, 64)
        lowercasePlural = acstr(d, 939, 65)
    }

    /// Flags 0x0100/0x4000: hidden unless owned, instead of greyed.
    public var hidesWhenLocked: Bool { flags & 0x0100 != 0 || flags & 0x4000 != 0 }
    /// Flags 0x0800
    public var ignoresRequirements: Bool { flags & 0x0800 != 0 }
    /// Flags 0x0008
    public var cannotBeSold: Bool { flags & 0x0008 != 0 }
    /// Flags 0x0004
    public var persistsOnShipTrade: Bool { flags & 0x0004 != 0 }
    /// Flags 0x0020: the `H` NCB op, distinct from 0x0004.
    public var persistsOnMissionShipChange: Bool { flags & 0x0020 != 0 }
    /// Flags 0x1000: hides higher ids with equal DispWeight.
    public var suppressesHigherIDsAtSameWeight: Bool { flags & 0x1000 != 0 }
    /// Flags 0x2000
    public var showsInRanksSection: Bool { flags & 0x2000 != 0 }

    public var runningTextName: String {
        lowercaseName.isEmpty ? displayName : lowercaseName
    }
    public func runningTextName(count: Int) -> String {
        if count == 1 { return runningTextName }
        return lowercasePlural.isEmpty ? runningTextName : lowercasePlural
    }

    /// Single line: most names embed a literal `
    /// ` escape.
    public var outfitterDisplayName: String {
        outfitterName.isEmpty ? displayName : outfitterName.novaDisplayName.novaSingleLineName
    }
    /// Keeps the line break, for the 83×54 grid tile.
    public var outfitterGridName: String {
        outfitterName.isEmpty ? displayName : outfitterName.novaDisplayName.novaGridName
    }
    public var lowercaseDisplayName: String {
        lowercaseName.isEmpty ? displayName : lowercaseName
    }
    public var lowercasePluralDisplayName: String {
        lowercasePlural.isEmpty ? lowercaseDisplayName : lowercasePlural
    }

    public func value(of kind: OutfitModType) -> Int {
        modifiers.filter { $0.type == kind }.reduce(0) { $0 + $1.value }
    }
    public func has(_ kind: OutfitModType) -> Bool {
        modifiers.contains { $0.type == kind }
    }
    public var grantedWeapons: [Int] {
        modifiers.filter { $0.type == .weapon }.map(\.value)
    }
    public var ammoFor: [Int] {
        modifiers.filter { $0.type == .ammunition }.map(\.value)
    }
    public var mapModVals: [Int] {
        modifiers.filter { $0.type == .map }.map(\.value)
    }
    /// Charts are consumed on purchase so they can be re-bought elsewhere; stock records only say `Max 1`, which would allow one ever. Deliberate.
    public var isConsumableChart: Bool {
        !mapModVals.isEmpty && modifiers.allSatisfy { $0.type == .map }
    }
    public var cleanRecordGovts: [Int] {
        modifiers.filter { $0.type == .cleanRecord }.map(\.value)
    }
    public var increasesMaxOf: [Int] {
        modifiers.filter { $0.type == .increaseMax }.map(\.value)
    }
}

// MARK: gövt — government (diplomatic relations & behavior)

/// Hostile when one's `enemies` intersect the other's `classes`, or by xenophobe/attack flags.
public struct GovtRes {
    public let id: Int
    public let name: String

    public let voiceType: Int
    /// 0x004bd3c0: 0-7 either voice; 1000+ voice 1 only; 2000+ voice 0 only; else -1.
    public var voiceSet: Int {
        switch voiceType {
        case 0...7: return voiceType
        case 1000...1007: return voiceType - 1000
        case 2000...2007: return voiceType - 2000
        default: return -1
        }
    }
    public var fixedVoice: Int {
        switch voiceType {
        case 1000...1007: return 1
        case 2000...2007: return 0
        default: return -1
        }
    }
    public let flags1: UInt16
    public let flags2: UInt16
    public let scanFine: Int
    public let crimeTolerance: Int
    public let smugglePenalty: Int
    public let disablePenalty: Int
    public let boardPenalty: Int
    public let killPenalty: Int
    public let shootPenalty: Int
    public let initialRecord: Int
    /// @22; use `maxOddsRatio`.
    public let maxOdds: Int
    /// 0x004bd3c0: × 0.01, min 0.01, so <= 0 means almost never engage.
    public var maxOddsRatio: Double { max(0.01, Double(maxOdds) * 0.01) }
    /// The original skips any negative slot. Positional tests use `classSlots`.
    public let classes: [Int]
    /// -1 = empty. "Share a class" compares slot i with slot i only.
    public let classSlots: [Int]
    public let allies: [Int]
    public let enemies: [Int]
    /// @48; use `skillMult`.
    public let skillMultRaw: Int
    /// × 0.01, below 1 reads as 1.0. Scales speed and thrust (0x004640a0 / 0x004642e0).
    public var skillMult: Double { skillMultRaw < 1 ? 1.0 : Double(skillMultRaw) * 0.01 }
    /// `gövt.ScanMask` (Bible): 16-bit contraband jurisdiction mask. "If any of
    /// the 1 bits in a government's ScanMask field match any of the 1 bits in a
    /// mission's [or jünk type's, or outfit's] ScanMask field, that government
    /// will consider that cargo illegal." `0` = this govt polices nothing. @50,
    /// `WB16`, confirmed against real data: Federation `0x8000`, its sub-factions
    /// (Bureau `0x8008`, Civvies `0x8010`) inherit the `0x8000` bit — the same
    /// bit-space `mïsn.ScanMask@24` uses.
    public let scanMask: UInt16
    public let commName: String
    public let targetCode: String
    /// `Require` (Bible): AND'ed against the player's ship+outfit
    /// `Contribute` bits; unmet ⇒ can't land on any planet/station of this
    /// government at all ("useful for making travel permits"). @84, 8 bytes
    /// (`QB64`, same 64-bit shape as `OutfRes.contribute`/`.require` above).
    /// Confirmed against the real
    /// `gövt` TMPL + a raw `gövt #128` dump.
    public let require: UInt64
    /// @92, four words, 0-100.
    public let jamming: [Int]
    /// @100, 64 bytes.
    public let mediumName: String
    public let mapColor: NovaColor
    public let shipColor: NovaColor
    /// @172; values < 128 clamp to 128.
    public let interface: Int
    /// @174; < 128 falls back to PICT 9000.
    public let newsPic: Int

    public var xenophobic: Bool       { flags1 & 0x0001 != 0 } // attacks everyone except allies
    public var nosy: Bool             { flags1 & 0x0002 != 0 } // attacks player where he's a criminal
    public var alwaysAttacksPlayer: Bool { flags1 & 0x0004 != 0 }
    public var immuneToPlayer: Bool   { flags1 & 0x0008 != 0 }
    public var warshipsRetreat: Bool  { flags1 & 0x0010 != 0 } // retreat below 25% shields
    public var neverAttacksPlayer: Bool { flags1 & 0x0040 != 0 }
    public var warshipsTakeBribes: Bool { flags1 & 0x0200 != 0 }
    public var cantBeHailed: Bool     { flags1 & 0x0400 != 0 }
    public var startsDisabled: Bool   { flags1 & 0x0800 != 0 }
    public var persSkipsEscapePod: Bool { flags1 & 0x0100 != 0 }
    public var ignoredWhenAttacked: Bool { flags1 & 0x0020 != 0 }
    public var plundersBeforeKilling: Bool { flags1 & 0x1000 != 0 }
    public var nonTalkative: Bool     { flags2 & 0x0001 != 0 }
    /// Flags2 0x0010, not flags1 0x0010 (that is `warshipsRetreat`).
    public var roadsideAssistance: Bool { flags2 & 0x0010 != 0 }
    public var avoidsHypergates: Bool  { flags2 & 0x0020 != 0 }
    public var prefersHypergates: Bool { flags2 & 0x0040 != 0 }
    public var prefersWormholes: Bool  { flags2 & 0x0080 != 0 }

    public init(_ r: Resource) {
        id = r.id
        name = r.name.isEmpty ? "Govt \(r.id)" : r.name
        let d = r.data
        voiceType = ai16(d, 0)
        flags1 = au16(d, 2)
        flags2 = au16(d, 4)
        scanFine = ai16(d, 6)
        crimeTolerance = ai16(d, 8)
        smugglePenalty = ai16(d, 10)
        disablePenalty = ai16(d, 12)
        boardPenalty = ai16(d, 14)
        killPenalty = ai16(d, 16)
        shootPenalty = ai16(d, 18)
        initialRecord = ai16(d, 20)
        maxOdds = ai16(d, 22)
        classSlots = (0..<4).map { ai16(d, 24 + $0 * 2) }
        classes = classSlots.filter { $0 >= 0 }
        allies  = (0..<4).map { ai16(d, 32 + $0 * 2) }.filter { $0 >= 0 }
        enemies = (0..<4).map { ai16(d, 40 + $0 * 2) }.filter { $0 >= 0 }
        skillMultRaw = ai16(d, 48)
        scanMask = au16(d, 50)
        let rawName = acstr(d, 52, 16)
        commName = rawName.isEmpty ? name : rawName
        let rawTarget = acstr(d, 68, 16).trimmingCharacters(in: .whitespaces)
        targetCode = rawTarget.isEmpty ? name : rawTarget
        require = au64(d, 84)
        jamming = (0..<4).map { ai16(d, 92 + $0 * 2) }
        mediumName = acstr(d, 100, 64)
        mapColor = acolor(d, 164)
        shipColor = acolor(d, 168)
        interface = ai16(d, 172)
        newsPic = ai16(d, 174)
    }
}

// MARK: düde — an AI ship archetype (what actually gets spawned)

public enum AIType: Int, Sendable {
    case wimpyTrader = 1   // flees at the first sign of trouble
    case braveTrader = 2   // fights back if attacked, then flees when hurt
    case warship = 3       // seeks out and attacks hostiles
    case interceptor = 4   // aggressive warship; pursues relentlessly
    case unknown = 0

    public init(raw: Int) { self = AIType(rawValue: raw) ?? .unknown }
    public var isTrader: Bool { self == .wimpyTrader || self == .braveTrader }
    public var isWarship: Bool { self == .warship || self == .interceptor }
}

public struct DudeRes {
    public let id: Int
    public let name: String
    public let aiTypeRaw: Int
    public let govt: Int
    public let flags: UInt16
    /// +0x06: Greetings content: 0x1000 trade tip, 0x2000 disaster, 0x4000 STR# 7500+(bits & 0xfff), 0x8000 govt quotes.
    public let infoTypes: UInt16
    /// (class id, probability 0...100), summing to about 100.
    public let ships: [(shipID: Int, prob: Int)]

    public var aiType: AIType { AIType(raw: aiTypeRaw) }
    public var cantHitPlayer: Bool { flags & 0x0100 != 0 }

    // Same field as `cantHitPlayer`.
    public var carriesFood: Bool { flags & 0x0001 != 0 }
    public var carriesIndustrial: Bool { flags & 0x0002 != 0 }
    public var carriesMedical: Bool { flags & 0x0004 != 0 }
    public var carriesLuxury: Bool { flags & 0x0008 != 0 }
    public var carriesMetal: Bool { flags & 0x0010 != 0 }
    public var carriesEquipment: Bool { flags & 0x0020 != 0 }
    /// Empty means boarding is repelled: no loot.
    public var bootyCommodities: [Commodity] {
        [
            carriesFood ? .food : nil, carriesIndustrial ? .industrial : nil,
            carriesMedical ? .medical : nil, carriesLuxury ? .luxury : nil,
            carriesMetal ? .metal : nil, carriesEquipment ? .equipment : nil,
        ].compactMap { $0 }
    }

    public init(_ r: Resource) {
        id = r.id
        name = r.name.isEmpty ? "Dude \(r.id)" : r.name
        let d = r.data
        aiTypeRaw = ai16(d, 0)
        govt = ai16(d, 2)
        flags = au16(d, 4)
        infoTypes = au16(d, 6)
        var table: [(Int, Int)] = []
        for i in 0..<16 {
            let shipID = ai16(d, 8 + i * 2)
            let prob = ai16(d, 40 + i * 2)
            if shipID >= 128 && prob > 0 { table.append((shipID, prob)) }
        }
        ships = table
    }

    /// `roll` in 0..<total.
    public func pickShip(roll: Int) -> Int? {
        guard !ships.isEmpty else { return nil }
        let total = ships.reduce(0) { $0 + $1.prob }
        guard total > 0 else { return ships.first?.shipID }
        var acc = 0
        let target = ((roll % total) + total) % total
        for entry in ships {
            acc += entry.prob
            if target < acc { return entry.shipID }
        }
        return ships.last?.shipID
    }
}

// MARK: flët — a fleet (flagship + weighted escorts, and where it appears)

public struct FleetRes {
    public let id: Int
    public let name: String
    public let leadShip: Int
    public let escorts: [(shipID: Int, min: Int, max: Int)]
    public let govt: Int
    /// -1 = any; 128...2175 a `sÿst`; 10000+g govt g's systems.
    public let linkSystem: Int
    /// `AppearOn` (Bible): "a control bit test field that will cause a given
    /// fleet to appear only when the expression evaluates to true. If this
    /// field is left blank it will be ignored" (blank ⇒ always eligible).
    /// @30, 256-byte NCB test string. Offset confirmed against the real `flët` TMPL + a raw `flët #128` dump.
    public let appearOn: String
    /// @286: STR# shown on arrival; `#` becomes a random digit.
    public let hailQuote: Int
    public let flags: UInt16

    /// Flags 0x0001: freighters are `InherentAI` <= 2.
    public var freightersHaveRandomCargo: Bool { flags & 0x0001 != 0 }

    public init(_ r: Resource) {
        id = r.id
        name = r.name.isEmpty ? "Fleet \(r.id)" : r.name
        let d = r.data
        leadShip = ai16(d, 0)
        var e: [(Int, Int, Int)] = []
        for i in 0..<4 {
            let shipID = ai16(d, 2 + i * 2)
            let mn = ai16(d, 10 + i * 2)
            let mx = ai16(d, 18 + i * 2)
            if shipID >= 128 { e.append((shipID, max(0, mn), max(mn, mx))) }
        }
        escorts = e
        govt = ai16(d, 26)
        linkSystem = ai16(d, 28)
        appearOn = acstr(d, 30, 256)
        hailQuote = ai16(d, 286)
        flags = au16(d, 288)
    }
}

// MARK: wëap — weapon (makes the AI's "attack" real)

public enum WeaponGuidance: Int, Sendable {
    case unguided = -1
    case beam = 0
    case guided = 1
    case beamTurret = 3
    case turret = 4
    case freefallBomb = 5
    case rocket = 6
    case frontQuadrant = 7
    case rearQuadrant = 8
    case pointDefense = 9
    case pointDefenseBeam = 10
    case bay = 99
    case other = 1000

    public init(raw: Int) { self = WeaponGuidance(rawValue: raw) ?? .other }
}

public struct WeapRes {
    public let id: Int
    public let name: String
    public let reload: Int          // frames between shots (lower = faster)
    public let duration: Int        // projectile lifetime in frames
    public let armorDamage: Int
    public let shieldDamage: Int
    public let guidanceRaw: Int
    public let speed: Int           // projectile speed (px per frame at 30 fps)
    public let ammoType: Int        // −1 = no ammo; ≥0 draws from that ammo
    public let accuracy: Int        // spread in degrees (0 = perfect)
    /// A negative stored accuracy means fixed angle, no lead.
    public let firesAtFixedAngle: Bool
    public let impact: Int          // @20 knockback impulse (inversely ∝ target mass)
    public let fireSoundID: Int?
    public let explosionBoomID: Int?
    public let explosionIsBig: Bool
    public let loopSound: Bool
    public let proxRadius: Int
    public let blastRadius: Int
    public let beamLength: Int
    public let beamWidth: Int
    /// @54, 0x00RRGGBB.
    public let beamColor: NovaColor
    /// @58: outer edge; beams are a core-to-corona gradient with no sprite.
    public let coronaColor: NovaColor
    /// @52; higher = tighter core.
    public let coronaFalloff: Int
    /// @88: -1 centre, 0 gun, 1 turret, 2 guided, 3 beam.
    public let exitType: Int
    public let turnRate: Int        // for guided munitions
    public let maxAmmo: Int
    public let count: Int           // rounds consumed / fired per shot
    public let flagsRaw: UInt16
    public let seekerFlagsRaw: Int
    public let ionization: Int      // @74

    /// @14 + 3000.
    public let graphicSpinID: Int?
    /// @34: one point per this many frames; 0/-1 = none.
    public let decay: Int
    public let subCount: Int        // @62
    public let subID: Int           // @64 (>=128 to be valid)
    public let subTheta: Int        // @66 spread in degrees
    public let subLimit: Int        // @68 recursion cap
    /// @70, 30ths of a second.
    public let proxSafety: Int
    /// @90/@92; 0/-1 = no burst.
    public let burstCount: Int
    public let burstReload: Int
    /// @86. -1 → 0; other negatives push forward, so keep the sign.
    public let recoil: Int
    public let flags2Raw: UInt16
    /// @102: 0x0001 one ammo per burst, 0x0002 translucent, 0x0004 no refire until shot ends, 0x0010 closest exit, 0x0020 exclusive.
    public let flags3Raw: UInt16
    /// @104: PD hits a guided shot survives.
    public let durability: Int
    /// @36-46; velocity px/frame, life in frames; inactive if count <= 0.
    public let trailParticles: WeaponParticleSpec
    /// @76-84; count <= 0 falls back to a generic spark.
    public let hitParticles: WeaponParticleSpec
    /// @110: zig-zags per 100 px; 0 = straight.
    public let lightningDensity: Int
    /// @112, px.
    public let lightningAmplitude: Int
    /// @114; 0 = default bluish, decoded as nil.
    public let ionizeColor: NovaColor?
    /// @32 (inferred from field order): smoke cicn set; -1 = none, as all stock weapons.
    public let smokeSet: Int
    /// @94-@100, 0...100. Verified on stock: IR `[100,0,0,0]`, Radar `[0,100,0,0]`, EW `[0,0,0,100]`.
    public let jamVulnerability: [Int]

    /// Set n is `cicn` 1000+8n...1007+8n.
    public var smokeIconIDs: ClosedRange<Int>? {
        guard smokeSet >= 0 else { return nil }
        let base = 1000 + smokeSet * 8
        return base...(base + 7)
    }

    public var guidance: WeaponGuidance { WeaponGuidance(raw: guidanceRaw) }
    public var generatesSmallSmoke: Bool { flagsRaw & 0x0200 != 0 }
    public var generatesBigSmoke: Bool { flagsRaw & 0x0400 != 0 }
    public var persistentSmoke: Bool { flagsRaw & 0x0800 != 0 }
    public var isLightningBeam: Bool { lightningDensity > 0 }
    public var isFighterBay: Bool { guidance == .bay }
    /// Stored in `AmmoType`.
    public var fighterShipID: Int { ammoType }
    public var fighterCapacity: Int { max(0, maxAmmo) }
    public var firedBySecondTrigger: Bool { flagsRaw & 0x0002 != 0 }
    public var fireSimultaneously: Bool { flagsRaw & 0x0040 != 0 }
    public var penetratesShields: Bool { flagsRaw & 0x0020 != 0 }
    public var detonateOnExpire: Bool { flagsRaw & 0x8000 != 0 }
    public var usesShipWeaponSprite: Bool { flags2Raw & 0x0200 != 0 }
    public var isExclusive: Bool { flags3Raw & 0x0020 != 0 }
    public var cantRefireUntilShotEnds: Bool { flags3Raw & 0x0004 != 0 }
    public var firesFromClosestExit: Bool { flags3Raw & 0x0010 != 0 }
    public var translucentShots: Bool { flags3Raw & 0x0002 != 0 }
    public var oneAmmoPerBurst: Bool { flags3Raw & 0x0001 != 0 }
    public var spinShots: Bool { flagsRaw & 0x0001 != 0 }
    public var subIfExpire: Bool { flags2Raw & 0x0020 == 0 }
    public var subFireAtNearest: Bool { flags2Raw & 0x0010 != 0 }
    /// Also true for any non-guided weapon.
    public var proxHitAll: Bool { flags2Raw & 0x0008 != 0 || guidance != .guided }
    public var hasSubmunition: Bool { subID >= 128 && subCount > 0 }
    public var isBeam: Bool { guidance == .beam || guidance == .beamTurret || guidance == .pointDefenseBeam }
    public var isGuided: Bool {
        switch guidance { case .guided, .rocket, .frontQuadrant, .rearQuadrant: return true; default: return false }
    }
    public var isTurret: Bool { guidance == .turret || guidance == .beamTurret }
    public var cantFireWhileIonized: Bool { seekerFlagsRaw & 0x0020 != 0 }
    public var confusedByInterference: Bool { seekerFlagsRaw & 0x0008 != 0 }
    public var turnsAwayIfJammed: Bool { seekerFlagsRaw & 0x0010 != 0 }
    public var isPointDefense: Bool { guidance == .pointDefense || guidance == .pointDefenseBeam }
    /// Inverse of Flags 0x0080.
    public var vulnerableToPD: Bool { flagsRaw & 0x0080 == 0 }

    //
    // The bits below round out the Bible's four `wëap` flag tables. They were
    // decoded late, so unlike the
    // bits above each one names the system that consumes it.

    public var alwaysStartsOnFirstFrame: Bool { flagsRaw & 0x0004 != 0 }
    /// Fast = turn rate > 3.
    public var wontFireAtFastShips: Bool { flagsRaw & 0x0008 != 0 }
    public var blastSparesPlayer: Bool { flagsRaw & 0x0100 != 0 }
    public var turretBlindFront: Bool { flagsRaw & 0x1000 != 0 }
    public var turretBlindSides: Bool { flagsRaw & 0x2000 != 0 }
    public var turretBlindRear: Bool { flagsRaw & 0x4000 != 0 }

    public var proxIgnoresAsteroids: Bool { flags2Raw & 0x0004 != 0 }
    public var hidesAmmoCount: Bool { flags2Raw & 0x0040 != 0 }
    public var requiresKeyCarriedAboard: Bool { flags2Raw & 0x0080 != 0 }
    public var aiWontUse: Bool { flags2Raw & 0x0100 != 0 }
    public var isPlanetTypeWeapon: Bool { flags2Raw & 0x0400 != 0 }
    public var hiddenWhenOutOfAmmo: Bool { flags2Raw & 0x0800 != 0 }
    public var disablesOnly: Bool { flags2Raw & 0x1000 != 0 }
    public var beamDrawsUnderShips: Bool { flags2Raw & 0x2000 != 0 }
    public var firesWhileCloaked: Bool { flags2Raw & 0x4000 != 0 }
    public var tenTimesVersusAsteroids: Bool { flags2Raw & 0x8000 != 0 }

    public var passesOverAsteroids: Bool { seekerFlagsRaw & 0x0001 != 0 }
    public var decoyedByAsteroids: Bool { seekerFlagsRaw & 0x0002 != 0 }
    public var losesLockOffBoresight: Bool { seekerFlagsRaw & 0x4000 != 0 }
    public var mayAttackParentIfJammed: Bool { seekerFlagsRaw & 0x8000 != 0 }

    /// Radians off the nose; blind arcs are 90° on nose, beams and tail.
    public func turretCanBear(relativeBearing: Double) -> Bool {
        guard turretBlindFront || turretBlindSides || turretBlindRear else { return true }
        let twoPi = Double.pi * 2
        var a = relativeBearing.truncatingRemainder(dividingBy: twoPi)
        if a < 0 { a += twoPi }
        if a > .pi { a = twoPi - a }
        let quarter = Double.pi / 4
        if a <= quarter { return !turretBlindFront }            // ±45° of the nose
        if a >= .pi - quarter { return !turretBlindRear }       // ±45° of the tail
        return !turretBlindSides                                // the two beams
    }
    public var range: Double {
        if isBeam { return Double(max(beamLength, 50)) }
        return Double(speed) * Double(max(duration, 1))
    }

    public init(_ r: Resource) {
        id = r.id
        name = r.name.isEmpty ? "Weapon \(r.id)" : r.name
        let d = r.data
        reload = ai16(d, 0)
        duration = ai16(d, 2)
        armorDamage = ai16(d, 4)
        shieldDamage = ai16(d, 6)
        guidanceRaw = ai16(d, 8)
        speed = ai16(d, 10)
        ammoType = ai16(d, 12)
        let rawGraphic = ai16(d, 14)
        // 0x0041fd30 indexes the shot table with the raw value; only <0 or >255 fails.
        graphicSpinID = (rawGraphic < 0 || rawGraphic > 255) ? nil : rawGraphic + 3000
        let rawAccuracy = ai16(d, 16)
        accuracy = abs(rawAccuracy)
        firesAtFixedAngle = rawAccuracy < 0
        let rawSound = ai16(d, 18)
        fireSoundID = OriginalAudio.weaponSoundID(raw: rawSound)   // played only when ≥ 0
        impact = ai16(d, 20)
        // 0x004211d0: only ExplodType 0..63 (or 1000..1063) names a bööm.
        let rawBoom = ai16(d, 22)
        let boomIndex = rawBoom >= 1000 ? rawBoom - 1000 : rawBoom
        explosionBoomID = (0..<64).contains(boomIndex) ? boomID(raw: boomIndex) : nil
        explosionIsBig = ai16(d, 22) >= 1000
        let flags = au16(d, 28)
        loopSound = flags & 0x0010 != 0
        flagsRaw = flags
        seekerFlagsRaw = ai16(d, 30)
        smokeSet = ai16(d, 32)
        jamVulnerability = (0..<4).map { max(0, min(100, ai16(d, 94 + $0 * 2))) }
        decay = ai16(d, 34)
        ionization = ai16(d, 74)
        proxRadius = ai16(d, 24)
        blastRadius = ai16(d, 26)
        beamLength = ai16(d, 48)
        beamWidth = ai16(d, 50)
        coronaFalloff = ai16(d, 52)
        beamColor = acolor(d, 54)
        coronaColor = acolor(d, 58)
        subCount = ai16(d, 62)
        subID = ai16(d, 64)
        subTheta = ai16(d, 66)
        subLimit = ai16(d, 68)
        proxSafety = ai16(d, 70)
        flags2Raw = au16(d, 72)
        flags3Raw = au16(d, 102)
        durability = ai16(d, 104)
        let rawRecoil = ai16(d, 86)
        recoil = rawRecoil == -1 ? 0 : rawRecoil
        exitType = ai16(d, 88)
        burstCount = ai16(d, 90)
        burstReload = ai16(d, 92)
        turnRate = ai16(d, 106)
        maxAmmo = ai16(d, 108)
        count = ai16(d, 118)
        // Trail: @36 count, @38 velocity, @40/@42 life, @44 colour. Hit: @76 count, @78 life, @80 velocity, @82 colour.
        trailParticles = WeaponParticleSpec(count: ai16(d, 36), velocity: ai16(d, 38),
                                            lifeMin: ai16(d, 40), lifeMax: ai16(d, 42),
                                            color: acolor(d, 44))
        let hitLife = ai16(d, 78)
        hitParticles = WeaponParticleSpec(count: ai16(d, 76), velocity: ai16(d, 80),
                                          lifeMin: hitLife, lifeMax: hitLife,
                                          color: acolor(d, 82))
        lightningDensity = ai16(d, 110)
        lightningAmplitude = ai16(d, 112)
        // 0 = default bluish; nil avoids a black flash.
        ionizeColor = ai32(d, 114) == 0 ? nil : acolor(d, 114)
    }
}

/// Native units: particles per emit, px per 30 fps frame, frames.
public struct WeaponParticleSpec: Equatable {
    public let count: Int
    public let velocity: Int
    public let lifeMin: Int
    public let lifeMax: Int
    public let color: NovaColor
    public var isActive: Bool { count > 0 }
    public init(count: Int, velocity: Int, lifeMin: Int, lifeMax: Int, color: NovaColor) {
        self.count = count; self.velocity = velocity
        self.lifeMin = lifeMin; self.lifeMax = lifeMax; self.color = color
    }
}

// MARK: bööm — an explosion (sprite + sound), referenced by wëap/shïp explosion fields

/// Offsets per TMPL #500 and NovaJS `BoomResource.ts`.
public struct BoomRes {
    public let id: Int
    public let name: String
    public let animationRate: Int
    public let soundID: Int?
    public let graphicSpinID: Int

    public init(_ r: Resource) {
        id = r.id
        name = r.name.isEmpty ? "Boom \(r.id)" : r.name
        let d = r.data
        animationRate = ai16(d, 0)
        let rawSound = ai16(d, 2)
        soundID = OriginalAudio.boomSoundID(raw: rawSound)   // played only when 0 ≤ s < 64
        graphicSpinID = ai16(d, 4) + 400
    }
}
