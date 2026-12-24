import Foundation
import NovaSwiftKit

/// 100 units = one hyperjump.
public enum ShipFuel {
    public static let perJump: Double = 100
}

/// ModType 15. The boost is applied in `Ship.step`.
public struct Afterburner: Equatable {
    /// ModVal × 0.0333 per tick (0x0046e060).
    public var fuelPerSecond: Double

    public init(fuelPerSecond: Double) {
        self.fuelPerSecond = fuelPerSecond
    }
}

public struct Loadout {
    public var shipID: Int
    public var name: String

    public var speed: Int
    public var acceleration: Int
    public var turnRate: Int
    /// Summed ModType 9, hundredths of a degree per tick.
    public var turnBonus: Int = 0

    public var maxShield: Double
    public var maxArmor: Double
    public var shieldRechargePerSec: Double
    public var armorRechargePerSec: Double

    public var maxFuel: Double
    /// NPC rate (0x00463b30): `1/FuelRegen` per tick plus `count/ModVal` per ModType 18; negative drains.
    public var fuelRegenPerSec: Double
    /// The player's hull term needs shïp Flags 0x0008 (FL-07).
    public var playerFuelRegenPerSec: Double = 0
    public var afterburner: Afterburner?

    public var cargoCapacity: Int   // tons
    public var massCapacity: Int    // total free mass for outfits (tons)
    public var usedMass: Int        // mass consumed by installed outfits (tons)
    public var freeMass: Int { max(0, massCapacity - usedMass) }
    /// Negative `shïp.Holds`: can't buy outfits that trade cargo for mass.
    public var blocksMassExpansion: Bool

    public var maxGuns: Int
    public var maxTurrets: Int
    /// Gun-mount slots consumed by installed outfits flagged `oütf.Flags`
    /// `0x0001` ("this item is a fixed gun").
    public var usedGunSlots: Int
    /// Turret-mount slots consumed by installed outfits flagged `oütf.Flags`
    /// `0x0002` ("this item is a turret").
    public var usedTurretSlots: Int
    /// Gun mounts still free for a fixed-gun-flagged outfit purchase. Purchase-time
    /// code (e.g. `PilotStore.canBuyOutfit`) should check this — and
    /// `freeTurretSlots` — before allowing a `0x0001`/`0x0002`-flagged outfit to be
    /// bought, mirroring the existing `freeMass` check. Not yet enforced anywhere.
    public var freeGunSlots: Int { max(0, maxGuns - usedGunSlots) }
    public var freeTurretSlots: Int { max(0, maxTurrets - usedTurretSlots) }

    public var outfits: [Int: Int]  // outfit id → count
    /// ammo 0 = unlimited.
    public var weapons: [(id: Int, count: Int, ammo: Int)]

    public var jumpRange: Int { Int((maxFuel / ShipFuel.perJump).rounded(.down)) }
    /// Route systems per jump: Σ ModType 32, at least 1. Fuel and days charged per jump (FL-06).
    public var maxJumpHops: Int
    /// `FUN_0046cdd0`
    public var multiJumpDepth: Int = 1
    /// Class Flags2 0x0020 or ModType 37; skips brake and spin-up damping.
    public var instantJump: Bool = false
    /// ModType 22: extra travel days in the original; `quickHyperjump` reads it as speed-up.
    public var hyperspaceSpeedBonus: Int = 0

    /// `wëap` Guidance 99.
    public var fighterBays: [FighterBaySpec] = []

    /// ModType 17 bits: 0x2 radar-visible, 0x4 drops shields, 0x8 decloak on hit, 0x10-0x80 1/2/4/8 fuel/s, 0x100-0x800 shield/s, 0x1000 area.
    public var cloakFlags: Int = 0
    /// ModType 30: 0x1 radar, 0x2 screen, 0x4 target untargetable, 0x8 target cloaked.
    public var cloakScannerFlags: Int = 0
    /// ModType 24, subtracted from system `Interference`.
    public var interferenceReduction: Int = 0
    /// ModType 28
    public var murkModifier: Int = 0
    /// ModType 11 (OS-02). The hull's PodCount doesn't count.
    public var hasEscapePod: Bool = false
    /// ModType 20; needs an escape pod.
    public var hasAutoEject: Bool = false
    /// `shïp` Flags2 0x0040 or ModType 38.
    public var inertialess: Bool = false

    public var crew: Int = 0
    /// ModType 25, positive ModVal.
    public var marineCrew: Int = 0
    /// ModType 25 negative ModVal, stored positive (percentage points).
    public var captureOddsBonus: Int = 0
    /// ModType 40, added to `IonizeMax`.
    public var ionCapacityBonus: Int = 0
    /// ModType 39, added to `Deionize`.
    public var deionizeBonus: Int = 0
    /// ModTypes 33-36, one per jammer type; matched against `JamVuln1-4`.
    public var jamming: [Int] = [0, 0, 0, 0]
    /// ModType 31 or `shïp.Flags3` 0x0002.
    public var hasMiningScoop: Bool = false
    /// ModType 23: adjusts the 1000 no-jump radius.
    public var hyperspaceDistBonus: Int = 0
    /// ModType 19: 1 credit per unit on docking (0x004250f0).
    public var hasAutoRefuel: Bool = false
    /// ModType 13; ownership alone matters.
    public var hasDensityScanner: Bool = false
    /// ModType 49: only acts while disabled (0x0046e540). Stock "Repair Droids" (#437) are this despite their dësc. NPCs get it too.
    public var hasRepairSystem: Bool = false
    /// ModType 44: `gövt.Class` values blocked from reinforcing; -1 = all.
    public var reinforcementInhibitorClasses: Set<Int> = []
    /// ModType 48: `gövt.Class` values fooled; -1 = all.
    public var iffScramblerClasses: Set<Int> = []
    /// ModType 43, 0...1 per channel; last one fitted wins.
    public var paintColor: (r: Double, g: Double, b: Double)? = nil
    /// ModType 41
    public var hasGravityResist: Bool = false
    /// ModType 42
    public var hasStellarResist: Bool = false
}

public struct FighterBaySpec: Equatable, Sendable {
    public var bayWeaponID: Int
    /// `wëap.AmmoType`
    public var fighterShipID: Int
    /// `wëap.MaxAmmo` × bays.
    public var capacity: Int
    /// `wëap.Reload`, 30 fps.
    public var launchIntervalFrames: Int

    public init(bayWeaponID: Int, fighterShipID: Int, capacity: Int, launchIntervalFrames: Int) {
        self.bayWeaponID = bayWeaponID
        self.fighterShipID = fighterShipID
        self.capacity = capacity
        self.launchIntervalFrames = launchIntervalFrames
    }
}

extension OutfRes {
    /// `oütf.Flags 0x0001`: "This item is a fixed gun" — installs into a gun
    /// mount and competes with other `0x0001`/`0x0002`-flagged outfits for the
    /// hull's `ShipRes.maxGuns` count.
    public var isFixedGunOutfit: Bool { flags & 0x0001 != 0 }
    /// `oütf.Flags 0x0002`: "This item is a turret" — installs into a turret
    /// mount, competing for `ShipRes.maxTurrets`.
    public var isTurretOutfit: Bool { flags & 0x0002 != 0 }
    /// `oütf.Flags 0x0200`: "This item's total price is proportional to the
    /// player's ship's mass. (ship class Mass field is multiplied by this
    /// item's Cost field)" — Nova Bible.
    public var priceIsShipMassProportional: Bool { flags & 0x0200 != 0 }
    /// `oütf.Flags 0x0400`: "This item's total mass (at purchase) is
    /// proportional to the player's ship's mass" — `shipClass.Mass ×
    /// outfit.Mass / 100`, positive-mass items only. Nova Bible.
    public var massIsShipMassProportional: Bool { flags & 0x0400 != 0 }

    /// Never below the outfit's own mass (0x0046e950, EC-14).
    public func effectiveMass(shipMass: Int) -> Int {
        guard massIsShipMassProportional, mass > 0 else { return mass }
        return max(mass, shipMass * mass / 100)
    }

    /// Non-positive cost is free; scaled price never below base (0x0046e910, EC-14).
    public func effectiveCost(shipMass: Int) -> Int {
        guard cost > 0 else { return 0 }
        guard priceIsShipMassProportional else { return cost }
        return max(cost, shipMass * cost)
    }
}

extension Galaxy {
    public func effectiveMass(of outfit: OutfRes, forShip shipID: Int) -> Int {
        guard let s = game.ship(shipID) else { return outfit.mass }
        return outfit.effectiveMass(shipMass: s.mass)
    }

    public func effectiveCost(of outfit: OutfRes, forShip shipID: Int) -> Int {
        guard let s = game.ship(shipID) else { return outfit.cost }
        return outfit.effectiveCost(shipMass: s.mass)
    }

    /// DefaultItems are player-only (Bible); pass `includeDefaultItems: false` for AI ships.
    /// `includeHullWeapons` false for the player, whose stock weapons are already in `PlayerState.outfits`.
    /// `defaultItemCapabilities` reads DefaultItems for capabilities only, the original's NPC split (OS-01).
    public func loadout(shipID: Int, extraOutfits: [Int: Int] = [:],
                        includeDefaultItems: Bool = true,
                        includeHullWeapons: Bool = true,
                        defaultItemCapabilities: Bool = false) -> Loadout? {
        guard let s = game.ship(shipID) else {
            Log.world.error("Galaxy.loadout: ship id \(shipID) not found in game data — returning nil loadout")
            return nil
        }

        var outfitCounts: [Int: Int] = [:]
        if includeDefaultItems {
            for (oid, c) in s.outfits { outfitCounts[oid, default: 0] += c }
        }
        for (oid, c) in extraOutfits where c > 0 { outfitCounts[oid, default: 0] += c }

        var shieldStat = s.shield, armorStat = s.armor
        var shieldRechStat = s.shieldRecharge, armorRechStat = s.armorRecharge
        var speedStat = s.speed, accelStat = s.acceleration, turnStat = s.turnRate, turnBonus = 0
        var fuelCap = s.fuelCapacity
        // ModType 18 adds `count / ModVal` per tick (0x00463b30); zero ModVal skipped.
        var fuelScoopPerTick = 0.0
        var cargo = s.cargoSpace
        var maxGuns = s.maxGuns, maxTurrets = s.maxTurrets
        var usedMass = 0
        var usedGunSlots = 0, usedTurretSlots = 0
        var afterburnerFuel = 0, afterburnerOutfitID = Int.min
        var multiJumpBonus = 0
        // 0x0046d080
        var fastJump = s.flags2 & 0x0020 != 0
        var hyperspaceSpeed = 0
        var marineCrew = 0
        var captureOddsBonus = 0
        var cloakFlags = 0, cloakScannerFlags = 0
        var interferenceReduction = 0, murkModifier = 0
        var ionCapBonus = 0, deionizeBonus = 0
        var jammingBonus = [0, 0, 0, 0]
        // Hull Flags3 0x0002 drives only the AI miner (OS-11).
        var hasMiningScoop = false
        var hasEscapePod = false, hasAutoEject = false
        var inertialess = s.inertialess        // hull flag; an inertial-dampener outfit ORs in below
        var grantedWeapons: [Int: Int] = [:]   // weapon id → count
        var ammoAdds: [Int: Int] = [:]         // weapon id → extra ammo units
        var hyperspaceDistBonus = 0
        var hasAutoRefuel = false, hasDensityScanner = false, hasRepairSystem = false
        var reinforcementInhibitorClasses: Set<Int> = []
        var iffScramblerClasses: Set<Int> = []
        var paintColor: (r: Double, g: Double, b: Double)?
        var hasGravityResist = false, hasStellarResist = false

        // Sorted for determinism: the last paint wins and Double sums are order-dependent.
        for (oid, count) in outfitCounts.sorted(by: { $0.key < $1.key }) {
            guard let o = game.outfit(oid) else {
                Log.world.error("Galaxy.loadout: outfit id \(oid) (x\(count)) not found in game data for ship \(shipID) — skipped, its effects are missing from this loadout")
                continue
            }
            // Flags 0x0400: proportional-mass outfits scale with the hull's
            // own mass instead of contributing their flat `mass`.
            usedMass += o.effectiveMass(shipMass: s.mass) * count
            // Flags 0x0001/0x0002: fixed-gun/turret outfits compete for the
            // hull's MaxGuns/MaxTurrets mount counts.
            // Bookkeeping only here — enforcement at purchase time belongs to
            // `PilotStore`, via `Loadout.freeGunSlots`/`.freeTurretSlots`.
            if o.isFixedGunOutfit { usedGunSlots += count }
            if o.isTurretOutfit { usedTurretSlots += count }
            if o.techLevel < 0x7fff {
                if o.firstSlot.type == OutfitModType.weapon.rawValue {
                    grantedWeapons[o.firstSlot.value, default: 0] += count
                } else if o.firstSlot.type == OutfitModType.ammunition.rawValue {
                    ammoAdds[o.firstSlot.value, default: 0] += count
                }
            }
            for (type, value) in o.modifiers {
                let v = value * count
                switch type {
                case .shield:          shieldStat += v
                case .shieldRecharge:  shieldRechStat += v
                case .armor:           armorStat += v
                case .armorRecharge:   armorRechStat += v
                case .speed:           speedStat += v
                case .acceleration:    accelStat += v
                case .turnRate:        turnBonus += v               // ModVal × 0.01 deg/tick
                case .fuelCapacity:    fuelCap += v
                case .fuelRegen:       if value != 0 { fuelScoopPerTick += Double(count) / Double(value) }
                case .freeCargo:       cargo += v
                case .maxGuns:         maxGuns += value               // once per def (0x004656a0)
                case .maxTurrets:      maxTurrets += value
                case .afterburner:
                    // Last owned afterburner wins; no stacking.
                    if oid > afterburnerOutfitID { afterburnerFuel = value; afterburnerOutfitID = oid }
                case .multiJump:       multiJumpBonus += value    // once per def (0x0046cdd0)
                case .fastJump:        fastJump = true            // skips the jump's brake (FL-06)
                case .hyperspaceSpeed: hyperspaceSpeed += v        // faster jump entry/exit sequence
                // Weapons/ammo come from the first slot only, and not TechLevel 32767 (0x00463260).
                case .weapon, .ammunition: break
                case .marines:
                    // ModType 25: positive adds crew, negative adds capture-odds points.
                    if value >= 0 { marineCrew += v } else { captureOddsBonus += (-value) * count }
                case .cloak:           cloakFlags |= value          // ModVal = cloak flag bits
                case .cloakScanner:    cloakScannerFlags |= value   // ModVal = scanner flag bits
                case .interference:    interferenceReduction += v    // subtracts from system Interference
                case .murk:            murkModifier += v             // adjusts system Murk
                case .escapePod:       hasEscapePod = true           // ModType 11
                case .autoEject:       hasAutoEject = true           // ModType 20 (needs a pod)
                case .inertialDamper:  inertialess = true            // ModType 38 → no-inertia flight
                case .ionCapacity:     ionCapBonus += v              // ModType 40 → +max ion charge
                case .deionize:        deionizeBonus += v            // ModType 39 → +ion dissipation
                case .jam1: jammingBonus[0] += value                 // ModType 33, once per def (0x00464810)
                case .jam2: jammingBonus[1] += value                 // ModType 34
                case .jam3: jammingBonus[2] += value                 // ModType 35
                case .jam4: jammingBonus[3] += value                 // ModType 36
                case .miningScoop:     hasMiningScoop = true         // ModType 31 → collect asteroid yield
                case .hyperspaceDist:  hyperspaceDistBonus += v      // ModType 23 → no-jump zone radius delta
                case .autoRefuel:      hasAutoRefuel = true          // ModType 19 → free refuel at spaceport
                case .densityScanner:  hasDensityScanner = true      // ModType 13 → reveal target cargo
                case .repairSystem:    hasRepairSystem = true        // ModType 49 → self-repair while disabled
                case .reinforcementInhibitor:
                    reinforcementInhibitorClasses.insert(value)      // ModType 44 → govt class (-1 = all)
                case .iffScrambler:
                    iffScramblerClasses.insert(value)                // ModType 48 → govt class (-1 = all)
                case .paint:
                    let u = UInt16(truncatingIfNeeded: value)
                    let r = Double((u >> 10) & 0x1F) / 31.0
                    let g = Double((u >> 5) & 0x1F) / 31.0
                    let b = Double(u & 0x1F) / 31.0
                    paintColor = (r, g, b)
                case .gravityResist: hasGravityResist = true   // ModType 41
                case .stellarResist: hasStellarResist = true   // ModType 42
                // ModTypes 27, 41-43, 47, 50 are handled elsewhere (purchase code or app layer), not here.
                default: break
                }
            }
        }

        // AI ships take capabilities, not stats, from DefaultItems (OS-01).
        if !includeDefaultItems && defaultItemCapabilities {
            for (oid, count) in s.outfits {
                guard let o = game.outfit(oid) else { continue }
                for (type, value) in o.modifiers {
                    switch type {
                    case .cloak:          cloakFlags |= value
                    case .cloakScanner:   cloakScannerFlags |= value
                    case .fuelRegen:      if value != 0 { fuelScoopPerTick += Double(count) / Double(value) }
                    case .miningScoop:    hasMiningScoop = true
                    case .fastJump:       fastJump = true
                    case .multiJump:      multiJumpBonus += value
                    case .repairSystem:   hasRepairSystem = true
                    case .jam1:           jammingBonus[0] += value
                    case .jam2:           jammingBonus[1] += value
                    case .jam3:           jammingBonus[2] += value
                    case .jam4:           jammingBonus[3] += value
                    default: break
                    }
                }
            }
        }

        var byID: [Int: (count: Int, ammo: Int)] = [:]
        for w in s.weapons {
            // The player already owns these as outfits.
            if !includeHullWeapons, game.outfitInstalling(weapon: w.id) != nil { continue }
            let e = byID[w.id] ?? (0, 0)
            byID[w.id] = (e.count + max(1, w.count), e.ammo + max(0, w.ammo))
        }
        for (wid, c) in grantedWeapons {
            let e = byID[wid] ?? (0, 0); byID[wid] = (e.count + c, e.ammo)
        }
        for (wid, a) in ammoAdds {
            // Ammo goes to every mount whose `AmmoType + 128` names this weapon, so turret and pod variants share a pool.
            for (mountID, entry) in byID {
                guard let mountSpec = game.weapon(mountID), mountSpec.ammoType >= 0,
                      128 + mountSpec.ammoType == wid else { continue }
                var e = entry
                e.ammo += a
                byID[mountID] = e
            }
        }
        // Bays stay in `weapons` too (ammo = capacity) so they're selectable as secondaries.
        var fighterBays: [FighterBaySpec] = []
        for (wid, entry) in byID.sorted(by: { $0.key < $1.key }) where game.weapon(wid)?.isFighterBay == true {
            guard let w = game.weapon(wid) else { continue }
            let capacity = w.fighterCapacity * max(1, entry.count)
            fighterBays.append(FighterBaySpec(bayWeaponID: wid, fighterShipID: w.fighterShipID,
                                              capacity: capacity,
                                              launchIntervalFrames: max(1, w.reload)))
            byID[wid] = (entry.count, capacity)
        }
        let weapons = byID.map { (id: $0.key, count: $0.value.count, ammo: $0.value.ammo) }
            .sorted { $0.id < $1.id }

        // FuelRegen is frames per unit.
        let hullFuelPerTick = s.fuelRegen > 0 ? 1.0 / Double(s.fuelRegen) : 0
        let ticks = OriginalClock.ticksPerSecond

        let afterburner = afterburnerOutfitID != Int.min
            ? Afterburner(fuelPerSecond: Double(afterburnerFuel) * 0.0333 * OriginalClock.ticksPerSecond) : nil

        return Loadout(
            shipID: s.id, name: s.displayName,
            speed: max(0, speedStat), acceleration: max(0, accelStat), turnRate: max(0, turnStat),
            turnBonus: turnBonus,
            maxShield: Double(max(0, shieldStat)) * combatTuning.hpScale,
            maxArmor: Double(max(1, armorStat)) * combatTuning.hpScale,
            shieldRechargePerSec: max(0, Double(shieldRechStat) * 0.03),
            armorRechargePerSec: max(0, Double(armorRechStat) * 0.03),
            // Clamped 0...32000 (0x00463a20).
            maxFuel: Double(min(32000, max(0, fuelCap))),
            fuelRegenPerSec: (hullFuelPerTick + fuelScoopPerTick) * ticks,
            playerFuelRegenPerSec: ((s.flags & 0x0008 != 0 ? hullFuelPerTick : 0) + fuelScoopPerTick) * ticks,
            afterburner: afterburner,
            cargoCapacity: max(0, cargo),
            // The loader adds stock fittings' mass to FreeMass (0x004bd3c0, EC-08), so a stock hull shows exactly its resource FreeMass.
            massCapacity: s.freeMass + game.stockFittingMass(s), usedMass: usedMass,
            blocksMassExpansion: s.blocksMassExpansion,
            maxGuns: maxGuns, maxTurrets: maxTurrets,
            usedGunSlots: usedGunSlots, usedTurretSlots: usedTurretSlots,
            outfits: outfitCounts, weapons: weapons,
            // The fire block advances depth - 1 systems, at least one (OQ A3).
            maxJumpHops: max(1, multiJumpBonus),
            multiJumpDepth: max(1, 1 + multiJumpBonus),
            instantJump: fastJump,
            hyperspaceSpeedBonus: hyperspaceSpeed,
            fighterBays: fighterBays,
            cloakFlags: cloakFlags, cloakScannerFlags: cloakScannerFlags,
            interferenceReduction: interferenceReduction, murkModifier: murkModifier,
            hasEscapePod: hasEscapePod, hasAutoEject: hasAutoEject, inertialess: inertialess,
            crew: max(0, s.crew), marineCrew: marineCrew, captureOddsBonus: captureOddsBonus,
            ionCapacityBonus: ionCapBonus, deionizeBonus: deionizeBonus,
            jamming: jammingBonus.map { max(0, min(100, $0)) }, hasMiningScoop: hasMiningScoop,
            hyperspaceDistBonus: hyperspaceDistBonus,
            hasAutoRefuel: hasAutoRefuel, hasDensityScanner: hasDensityScanner,
            hasRepairSystem: hasRepairSystem,
            reinforcementInhibitorClasses: reinforcementInhibitorClasses,
            iffScramblerClasses: iffScramblerClasses,
            paintColor: paintColor,
            hasGravityResist: hasGravityResist, hasStellarResist: hasStellarResist)
    }

    /// Pass `includeDefaultItems: false, defaultItemCapabilities: true` for AI spawns. Falls back to `makeShip`.
    public func makeLoadedShip(_ shipID: Int, government govt: Int? = nil,
                               extraOutfits: [Int: Int] = [:],
                               at position: Vec2 = Vec2(), angle: Double = 0,
                               skillScale: Double? = nil,
                               includeDefaultItems: Bool = true,
                               includeHullWeapons: Bool = true,
                               defaultItemCapabilities: Bool = false) -> Ship? {
        guard let lo = loadout(shipID: shipID, extraOutfits: extraOutfits,
                               includeDefaultItems: includeDefaultItems,
                               includeHullWeapons: includeHullWeapons,
                               defaultItemCapabilities: defaultItemCapabilities) else {
            Log.world.error("Galaxy.makeLoadedShip: loadout(\(shipID)) failed — falling back to an unequipped makeShip(\(shipID))")
            return makeShip(shipID, government: govt, at: position, angle: angle, skillScale: skillScale)
        }
        // Must match SpriteTextures.rotationFrames; `shän` counts are animation sets, not headings.
        let shan = game.shan(shipID)
        let frames = 36
        let radius: Double = shan.map { max(10, Double(max($0.baseWidth, $0.baseHeight)) / 2) } ?? 18
        let shipRes = game.ship(shipID)
        let baseStats = ShipStats(speed: lo.speed, acceleration: lo.acceleration,
                                  turnRate: lo.turnRate, turnBonus: lo.turnBonus,
                                  rotationFrames: frames, tuning: flightTuning)
        let stats = skilledStats(baseStats, skillScale: skillScale,
                                 government: govt ?? shipRes?.inherentCombatGovt ?? independentGovt, game: game)
        let ship = Ship(name: lo.name, stats: stats, position: position, angle: angle)
        ship.shipTypeID = shipID
        ship.explosionSoundID = shipRes.flatMap { game.deathExplosionSoundID($0) }
        ship.explosionBoomID = shipRes.flatMap { $0.finalExplosionBoomID ?? $0.breakupExplosionBoomID }
        // `inherentGovt` is encoded (1130 = attributes-only govt 130); use the decoded combat govt.
        ship.government = govt ?? shipRes?.inherentCombatGovt ?? independentGovt
        ship.radius = radius
        ship.exitPoints = exitPoints(forShip: shipID)
        ship.combatStrength = Double(max(1, shipRes?.strength ?? 1))
        ship.disableArmorFraction = (shipRes.map { $0.flags & 0x0010 != 0 } ?? false) ? Ship.lowDisableFraction : Ship.standardDisableFraction
        ship.fleeWhenOutOfAmmo = shipRes?.fleeWhenOutOfAmmo ?? false
        ship.ionizeMax = Double(max(0, shipRes?.ionizeMax ?? 0) + lo.ionCapacityBonus)
        ship.deionizePerSec = (shipRes?.deionizePerTick ?? 1.0) * 30 + Double(lo.deionizeBonus) * 0.3
        ship.jamming = lo.jamming
        ship.rawTurnRate = shipRes?.turnRate ?? 0
        ship.keyCarriedShipID = shipRes?.keyCarriedShipID ?? -1
        ship.hasMiningScoop = lo.hasMiningScoop
        ship.maxShield = lo.maxShield; ship.shield = lo.maxShield
        ship.maxArmor = lo.maxArmor; ship.armor = lo.maxArmor
        ship.shieldRechargePerSec = lo.shieldRechargePerSec
        ship.armorRechargePerSec = lo.armorRechargePerSec
        ship.maxFuel = lo.maxFuel; ship.fuel = lo.maxFuel
        ship.fuelRegenPerSec = lo.fuelRegenPerSec
        ship.afterburner = lo.afterburner
        ship.cargoCapacity = lo.cargoCapacity
        ship.crew = lo.crew
        ship.marineCrew = lo.marineCrew
        ship.captureOddsBonus = lo.captureOddsBonus
        ship.fighterBays = lo.fighterBays.map { Ship.FighterBay(spec: $0) }
        ship.inertialess = lo.inertialess
        ship.cloakFlags = lo.cloakFlags
        ship.cloakScannerFlags = lo.cloakScannerFlags
        ship.interferenceReduction = lo.interferenceReduction
        ship.murkModifier = lo.murkModifier
        ship.hasEscapePod = lo.hasEscapePod
        ship.hasAutoEject = lo.hasAutoEject
        ship.hasRepairSystem = lo.hasRepairSystem
        ship.instantJump = lo.instantJump
        ship.hasDensityScanner = lo.hasDensityScanner
        ship.reinforcementInhibitorClasses = lo.reinforcementInhibitorClasses
        ship.iffScramblerClasses = lo.iffScramblerClasses
        ship.paintColor = lo.paintColor
        ship.hullShieldsStellars = shipRes?.ignoresDeadlyStellars ?? false
        ship.hasGravityResistOutfit = lo.hasGravityResist
        ship.hasStellarResistOutfit = lo.hasStellarResist
        if let shipRes { ship.applyHullTraits(shipRes) }

        var mounts: [WeaponMount] = []
        for w in lo.weapons {
            guard let spec = weaponSpec(w.id) else { continue }
            let n = max(1, min(w.count, 12))
            // -1 (unlimited) depends on whether the weapon tracks ammo, not on `w.ammo > 0`: an empty launcher has 0.
            let ammo = spec.ammoPerShot > 0 ? max(0, w.ammo) : -1
            mounts.append(WeaponMount(spec: spec, ammo: ammo, count: n))
        }
        // One pool per AmmoType for the player (B-3); the loadout credited the whole pool to each mount.
        if !includeHullWeapons {
            var pools: [Int: AmmoPool] = [:]
            for m in mounts where (0...255).contains(m.spec.ammoTypeRaw) && m.spec.guidance != .bay && m.ammo >= 0 {
                let key = m.spec.ammoTypeRaw
                if let p = pools[key] { m.pool = p } else {
                    let p = AmmoPool(rounds: m.ammo)
                    pools[key] = p
                    m.pool = p
                }
            }
        }
        ship.weapons = mounts
        return ship
    }
}

extension NovaGame {
    /// The loader adds this to class FreeMass (0x004bd3c0); TechLevel >= 32767 items excluded.
    public func stockFittingMass(_ s: ShipRes) -> Int {
        var total = 0
        func add(_ oid: Int?, _ count: Int) {
            guard let oid, count > 0, let o = outfit(oid), o.techLevel < 0x7FFF else { return }
            total += o.effectiveMass(shipMass: s.mass) * count
        }
        for w in s.weapons {
            add(outfitInstalling(weapon: w.id), w.count)
            add(outfitLoadingAmmo(for: w.id), w.ammo)
        }
        for (oid, count) in s.outfits { add(oid, count) }
        return total
    }
}
