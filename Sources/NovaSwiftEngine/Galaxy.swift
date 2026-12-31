import Foundation
import NovaSwiftKit

/// `canLand` requires landable and inhabited: the AI never travels to bare rocks.
public struct StellarBody {
    public let id: Int
    public let position: Vec2
    public let radius: Double
    public let canLand: Bool
    /// Without the inhabited requirement: the player may land on uninhabited bodies.
    public let isLandable: Bool
    public let government: Int
    public let isHypergate: Bool
    public let isWormhole: Bool
    /// `spöb.Flags2` 0x0100; unused by stock data.
    public let isDeadly: Bool
    public let gateEmergeAngle: Double?
    public var isGate: Bool { isHypergate || isWormhole }
    /// `spöb.Weapon`, resolved at system build; nil = unarmed.
    public let defenseWeapon: WeaponSpec?
    /// `spöb.Flags2` 0x0200
    public let firesOnlyWhenProvoked: Bool
    /// @572. 0 (all stock bodies) = invulnerable.
    public let strength: Double
    public let explosionBoomID: Int?
    /// `spöb.Explosion` 1000-1063: extra sparks.
    public let explosionHasSparks: Bool
    /// `DeadTime` @578, days; nil = never (-1).
    public let regenerationDays: Int?
    /// `spöb.Gravity` @568: positive pulls, negative pushes.
    public let gravity: Int
    public var isDestroyable: Bool { strength > 0 }
    /// `spöb.Flags` 0x20. AI-12 skips these unless a gate.
    public var isUninhabited = false

    public init(id: Int, position: Vec2, radius: Double, canLand: Bool, isLandable: Bool? = nil,
                government: Int = independentGovt, isHypergate: Bool = false,
                isWormhole: Bool = false, isDeadly: Bool = false, gateEmergeAngle: Double? = nil,
                defenseWeapon: WeaponSpec? = nil, firesOnlyWhenProvoked: Bool = false,
                strength: Double = 0, explosionBoomID: Int? = nil,
                explosionHasSparks: Bool = false, regenerationDays: Int? = nil,
                gravity: Int = 0) {
        self.gravity = gravity
        self.strength = strength; self.explosionBoomID = explosionBoomID
        self.explosionHasSparks = explosionHasSparks; self.regenerationDays = regenerationDays
        self.id = id; self.position = position; self.radius = radius; self.canLand = canLand
        self.isLandable = isLandable ?? canLand
        self.government = government; self.isHypergate = isHypergate
        self.isWormhole = isWormhole; self.isDeadly = isDeadly; self.gateEmergeAngle = gateEmergeAngle
        self.defenseWeapon = defenseWeapon; self.firesOnlyWhenProvoked = firesOnlyWhenProvoked
    }
}

public struct SystemContext {
    public var bodies: [StellarBody] = []
    public var center: Vec2 = Vec2()
    /// Default matches the small end of the 1400-3200 range, as a safe lookup-miss fallback.
    public var jumpRadius: Double = 1400
    public var spawnRadius: Double = 1190
    /// `sÿst.Govt`; independent = anyone armed may patrol.
    public var systemGovt: Int = independentGovt

    public init() {}
    public init(bodies: [StellarBody], center: Vec2 = Vec2(),
                jumpRadius: Double = 1400, spawnRadius: Double = 1190,
                systemGovt: Int = independentGovt) {
        self.bodies = bodies; self.center = center
        self.jumpRadius = jumpRadius; self.spawnRadius = spawnRadius
        self.systemGovt = systemGovt
    }
}

public struct ShipSpec {
    public let id: Int
    public let name: String
    public let stats: ShipStats
    public let maxShield: Double
    public let maxArmor: Double
    public let shieldRechargePerSec: Double
    public let armorRechargePerSec: Double
    public let radius: Double
    public let government: Int
    public let strength: Int
    /// `shïp.Flags` 0x0010 = 10%, else 33%.
    public let disableArmorFraction: Double
    public let skillVar: Int
    public let fleeWhenOutOfAmmo: Bool
    public let inertialess: Bool
    public let ionizeMax: Double
    public let deionizePerSec: Double
    public let mounts: [(spec: WeaponSpec, ammo: Int, count: Int)]
    public let explosionSoundID: Int?
    public let explosionBoomID: Int?
    public let exitPoints: ShipExitPoints?
}

extension Galaxy {
    /// `shän` y is already nose-positive: no sign flip (NovaJS negates because it is y-down).
    public func exitPoints(forShip shipID: Int) -> ShipExitPoints? {
        guard let shan = game.shan(shipID) else { return nil }
        func conv(_ pts: [ShanExitPoint]) -> [Vec2] {
            pts.map { Vec2(Double($0.x), Double($0.y)) }
        }
        func zs(_ pts: [ShanExitPoint]) -> [Double] {
            pts.map { Double($0.z) }
        }
        return ShipExitPoints(
            gun: conv(shan.gunPoints), turret: conv(shan.turretPoints),
            guided: conv(shan.guidedPoints), beam: conv(shan.beamPoints),
            gunZ: zs(shan.gunPoints), turretZ: zs(shan.turretPoints),
            guidedZ: zs(shan.guidedPoints), beamZ: zs(shan.beamPoints),
            upCompress: (x: Double(shan.upCompress.x), y: Double(shan.upCompress.y)),
            downCompress: (x: Double(shan.downCompress.x), y: Double(shan.downCompress.y)))
    }
}

/// `skillScale × gövt SkillMult` scales speed and thrust, never turn (0x004640a0 / 0x004642e0). nil for the player.
func skilledStats(_ stats: ShipStats, skillScale: Double?, government: Int, game: NovaGame?) -> ShipStats {
    guard let skillScale else { return stats }
    let skillMult = game?.govt(government)?.skillMult ?? 1
    return stats.scaled(speedAndThrust: skillScale * skillMult)
}

public final class Galaxy {
    public let game: NovaGame
    public let flightTuning: FlightTuning
    public let combatTuning: CombatTuning

    private var weaponCache: [Int: WeaponSpec] = [:]
    private var shipCache: [Int: ShipSpec] = [:]
    private var diplomacyCache: Diplomacy?
    private var fleetCatalogCache: [FleetRes]?
    private var hullMaskCache: [Int: HullCollisionMask?] = [:]
    private var shotMaskCache: [Int: SpriteMaskSet?] = [:]
    private var stellarMaskCache: [Int: SpriteMaskSet?] = [:]

    public init(game: NovaGame, flightTuning: FlightTuning = .default,
                combatTuning: CombatTuning = .default) {
        self.game = game
        self.flightTuning = flightTuning
        self.combatTuning = combatTuning
    }

    public func makeDiplomacy() -> Diplomacy {
        if let cached = diplomacyCache { return cached }
        let d = Diplomacy(govts: game.govts())
        diplomacyCache = d
        return d
    }

    /// `flët.LinkSyst` spawns fleets no `sÿst` lists; cached to avoid re-decoding per system.
    public func fleetCatalog() -> [FleetRes] {
        if let cached = fleetCatalogCache { return cached }
        let fleets = game.fleets()
        fleetCatalogCache = fleets
        return fleets
    }

    // MARK: Collision masks (WP-17)

    public struct HullCollisionMask {
        public let mask: SpriteMaskSet
        public let framesPerSet: Int

        /// Level-flight heading set only; banking and animation sets are close enough.
        public func frame(angle: Double) -> Int {
            min(SpriteFrames.headingFrame(angle: angle, frames: framesPerSet), mask.frameCount - 1)
        }
    }

    public func hullCollisionMask(_ shipTypeID: Int) -> HullCollisionMask? {
        if let hit = hullMaskCache[shipTypeID] { return hit }
        var result: HullCollisionMask?
        if shipTypeID >= 128, let mask = game.shipCollisionMask(shipTypeID) {
            let perSet = game.shan(shipTypeID)?.framesPerSet ?? 36
            result = HullCollisionMask(mask: mask, framesPerSet: max(1, min(perSet, mask.frameCount)))
        }
        hullMaskCache[shipTypeID] = .some(result)
        return result
    }

    public func stellarCollisionMask(_ spobID: Int) -> SpriteMaskSet? {
        if let hit = stellarMaskCache[spobID] { return hit }
        let mask = game.spobCollisionMask(spobID)
        stellarMaskCache[spobID] = .some(mask)
        return mask
    }

    public func shotCollisionMask(spinID: Int) -> SpriteMaskSet? {
        if let hit = shotMaskCache[spinID] { return hit }
        let mask = game.weaponCollisionMask(spinID: spinID)
        shotMaskCache[spinID] = .some(mask)
        return mask
    }


    public func weaponSpec(_ id: Int) -> WeaponSpec? {
        if let cached = weaponCache[id] { return cached }
        guard let w = game.weapon(id) else {
            // Otherwise the ship silently loses the mount.
            Log.world.error("Galaxy: weapon id \(id) not found in game data — any mount referencing it will be silently dropped")
            return nil
        }
        let spec = WeaponSpec(w, tuning: combatTuning)
        weaponCache[id] = spec
        return spec
    }

    func hullRadius(_ shipID: Int) -> Double {
        game.shipFrameSize(shipID).map { max(10, Double(max($0.width, $0.height)) / 2) } ?? 18
    }

    public func shipSpec(_ id: Int) -> ShipSpec? {
        if let cached = shipCache[id] { return cached }
        guard let s = game.ship(id) else {
            // Otherwise the spawn fails silently.
            Log.world.error("Galaxy: ship id \(id) not found in game data — makeShip(\(id)) will silently return nil")
            return nil
        }

        // `shän` counts are animation sets, not headings; must match SpriteTextures.rotationFrames.
        let frames = 36
        let stats = ShipStats(speed: s.speed, acceleration: s.acceleration,
                              turnRate: s.turnRate, rotationFrames: frames, tuning: flightTuning)
        let radius = hullRadius(id)

        var mounts: [(WeaponSpec, Int, Int)] = []
        for w in s.weapons {
            guard let spec = weaponSpec(w.id) else { continue }
            // Ammo pools across the group.
            let n = max(1, min(w.count, 12))
            mounts.append((spec, w.ammo > 0 ? w.ammo : -1, n))
        }

        let spec = ShipSpec(
            id: s.id, name: s.displayName, stats: stats,
            maxShield: Double(s.shield) * combatTuning.hpScale,
            maxArmor: Double(max(1, s.armor)) * combatTuning.hpScale,
            shieldRechargePerSec: max(0, Double(s.shieldRecharge) * 0.03),
            armorRechargePerSec: Double(s.armorRecharge) * 0.03,
            radius: radius, government: s.inherentCombatGovt, strength: s.strength,
            disableArmorFraction: (s.flags & 0x0010 != 0) ? Ship.lowDisableFraction : Ship.standardDisableFraction, skillVar: s.skillVar,
            fleeWhenOutOfAmmo: s.fleeWhenOutOfAmmo, inertialess: s.inertialess,
            ionizeMax: Double(max(0, s.ionizeMax)),
            deionizePerSec: s.deionizePerTick * 30,
            mounts: mounts, explosionSoundID: game.deathExplosionSoundID(s),
            explosionBoomID: s.finalExplosionBoomID ?? s.breakupExplosionBoomID,
            exitPoints: exitPoints(forShip: id))
        shipCache[id] = spec
        return spec
    }


    /// 0x0046b870: `(range(2p + 1) + 100 - p) × 0.01`, p = `SkillVar`.
    /// Fleet members, përs, defenders and hired escorts roll the first `shïp` (nil).
    public func skillVarianceScale(classOf shipID: Int?, rng: inout NovaRandom) -> Double {
        let p = game.ship(shipID ?? 128)?.skillVar ?? 1
        return Double(rng.range(2 * p + 1) + 100 - p) * 0.01
    }

    public func makeShip(_ shipID: Int, government govt: Int? = nil,
                         at position: Vec2 = Vec2(), angle: Double = 0,
                         skillScale: Double? = nil) -> Ship? {
        guard let spec = shipSpec(shipID) else { return nil }
        let stats = skilledStats(spec.stats, skillScale: skillScale,
                                 government: govt ?? spec.government, game: game)
        let ship = Ship(name: spec.name, stats: stats, position: position, angle: angle)
        ship.shipTypeID = shipID
        ship.explosionSoundID = spec.explosionSoundID
        ship.explosionBoomID = spec.explosionBoomID
        ship.government = govt ?? spec.government
        ship.radius = spec.radius
        ship.exitPoints = spec.exitPoints
        ship.maxShield = spec.maxShield; ship.shield = spec.maxShield
        ship.maxArmor = spec.maxArmor; ship.armor = spec.maxArmor
        ship.shieldRechargePerSec = spec.shieldRechargePerSec
        ship.armorRechargePerSec = spec.armorRechargePerSec
        ship.weapons = spec.mounts.map { WeaponMount(spec: $0.spec, ammo: $0.ammo, count: $0.count) }
        ship.combatStrength = Double(max(1, spec.strength))
        ship.disableArmorFraction = spec.disableArmorFraction
        ship.fleeWhenOutOfAmmo = spec.fleeWhenOutOfAmmo
        ship.inertialess = spec.inertialess
        ship.ionizeMax = spec.ionizeMax
        ship.deionizePerSec = spec.deionizePerSec
        if let res = game.ship(shipID) { ship.applyHullTraits(res) }
        return ship
    }

    public func systemContext(for systemID: Int) -> SystemContext {
        guard let sys = game.system(systemID) else {
            Log.world.error("Galaxy: system id \(systemID) not found in game data — falling back to an empty SystemContext (no stellar bodies)")
            return SystemContext()
        }
        var bodies: [StellarBody] = []
        for spobID in sys.spobs {
            guard let s = game.spob(spobID) else { continue }
            // `spöb.X/Y` is y-down like `sÿst.X/Y`; flip it.
            let pos = Vec2(Double(s.x), Double(-s.y))
            let radius = Double(game.spobSprite(spobID)?.frameWidth ?? 48) / 2
            // AI trade stops exclude gates. Emerge angle: degrees clockwise from north.
            bodies.append(StellarBody(
                id: spobID, position: pos, radius: radius,
                canLand: s.isLandable && !s.isUninhabited, isLandable: s.isLandable,
                government: s.government, isHypergate: s.isHypergate, isWormhole: s.isWormhole,
                isDeadly: s.isDeadly,
                gateEmergeAngle: s.gateEmergeAngle.map { $0 * .pi / 180 },
                defenseWeapon: s.defenseWeaponID.flatMap { weaponSpec($0) },
                firesOnlyWhenProvoked: s.firesWeaponOnlyWhenProvoked,
                strength: Double(max(0, s.strength)),
                explosionBoomID: s.explosionBoomID,
                explosionHasSparks: s.explosionHasSparks,
                regenerationDays: s.regenerationDays,
                gravity: s.gravity))
            bodies[bodies.count - 1].isUninhabited = s.isUninhabited
        }
        // Centre of the stellars, not the world origin.
        let center: Vec2
        if bodies.isEmpty {
            center = Vec2()
        } else {
            let sum = bodies.reduce(Vec2()) { $0 + $1.position }
            center = sum * (1.0 / Double(bodies.count))
        }
        // 80th-percentile stellar distance, so one far outlier doesn't stretch the jump radius.
        let dists = bodies.map { ($0.position - center).length }.sorted()
        let ref: Double = dists.isEmpty ? 900
            : dists[min(dists.count - 1, Int((Double(dists.count - 1) * 0.8).rounded()))]
        let jumpRadius = min(3200, max(1400, ref * 1.1 + 400))
        return SystemContext(bodies: bodies, center: center,
                             jumpRadius: jumpRadius, spawnRadius: jumpRadius * 0.85,
                             systemGovt: sys.government)
    }
}
