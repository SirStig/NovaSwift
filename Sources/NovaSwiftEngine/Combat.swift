import Foundation
import NovaSwiftKit

public struct CombatTuning {
    /// `wëap.Speed` is px per frame × 100 at 30 fps, so ×0.3 (unlike ship `Speed`).
    public var unitToPxPerSec: Double = 0.3
    public var framesPerSecond: Double = 30
    public var damageScale: Double = 1.0
    public var hpScale: Double = 1.0
    public var playerDamageScale: Double = 1.0

    public static let `default` = CombatTuning()
}

/// From `wëap.exitType`; picks the `shän` exit point set.
public enum WeaponExitType: Hashable {
    case center, gun, turret, guided, beam

    public init(raw: Int) {
        switch raw {
        case 0: self = .gun
        case 1: self = .turret
        case 2: self = .guided
        case 3: self = .beam
        default: self = .center
        }
    }
}

public struct Submunition {
    public let weaponID: Int
    public let count: Int
    public let thetaRadians: Double
    public let limit: Int
    public let ifExpire: Bool
    public let fireAtNearest: Bool
    public init(weaponID: Int, count: Int, thetaRadians: Double, limit: Int,
                ifExpire: Bool, fireAtNearest: Bool) {
        self.weaponID = weaponID; self.count = count; self.thetaRadians = thetaRadians
        self.limit = limit; self.ifExpire = ifExpire; self.fireAtNearest = fireAtNearest
    }
}

/// The `wëap` flag bits that don't need unit conversion — carried verbatim from
/// the decoded resource into the sim so `WeaponSpec` doesn't grow twenty more
/// initializer parameters. Everything here defaults to "off", which is the
/// behaviour the engine had before these bits were decoded, so a synthetic spec
/// built by a test keeps its old semantics unless it opts in.
public struct WeaponBehaviorFlags: Sendable, Equatable {
    public var wontFireAtFastShips = false
    public var blastSparesPlayer = false
    public var turretBlindFront = false
    public var turretBlindSides = false
    public var turretBlindRear = false
    public var alwaysStartsOnFirstFrame = false
    public var proxIgnoresAsteroids = false
    public var hidesAmmoCount = false
    /// `Flags2` 0x0080: needs a `KeyCarried` ship aboard.
    public var requiresKeyCarriedAboard = false
    public var aiWontUse = false
    /// `Flags2` 0x0400: planet-type ships and destroyable stellars only.
    public var isPlanetTypeWeapon = false
    public var hiddenWhenOutOfAmmo = false
    /// `Flags2` 0x1000: stops at the disable threshold.
    public var disablesOnly = false
    public var beamDrawsUnderShips = false
    public var firesWhileCloaked = false
    /// `Flags2` 0x8000: ×10 armor damage (mining lasers).
    public var tenTimesVersusAsteroids = false
    public var passesOverAsteroids = false
    public var decoyedByAsteroids = false
    /// Seeker 0x4000: lock lost outside the forward cone.
    public var losesLockOffBoresight = false
    public var mayAttackParentIfJammed = false
    public var smokeSet = -1
    /// `wëap` Flags 0x0800; the player's tick also reads it to drop a secondary that can't fire.
    public var persistentSmoke = false
    /// `JamVuln1-4`, percent, always four entries.
    public var jamVulnerability: [Int] = [0, 0, 0, 0]

    public init() {}

    public init(_ w: WeapRes) {
        wontFireAtFastShips = w.wontFireAtFastShips
        blastSparesPlayer = w.blastSparesPlayer
        turretBlindFront = w.turretBlindFront
        turretBlindSides = w.turretBlindSides
        turretBlindRear = w.turretBlindRear
        alwaysStartsOnFirstFrame = w.alwaysStartsOnFirstFrame
        proxIgnoresAsteroids = w.proxIgnoresAsteroids
        hidesAmmoCount = w.hidesAmmoCount
        requiresKeyCarriedAboard = w.requiresKeyCarriedAboard
        aiWontUse = w.aiWontUse
        isPlanetTypeWeapon = w.isPlanetTypeWeapon
        hiddenWhenOutOfAmmo = w.hiddenWhenOutOfAmmo
        disablesOnly = w.disablesOnly
        beamDrawsUnderShips = w.beamDrawsUnderShips
        firesWhileCloaked = w.firesWhileCloaked
        tenTimesVersusAsteroids = w.tenTimesVersusAsteroids
        passesOverAsteroids = w.passesOverAsteroids
        decoyedByAsteroids = w.decoyedByAsteroids
        losesLockOffBoresight = w.losesLockOffBoresight
        mayAttackParentIfJammed = w.mayAttackParentIfJammed
        smokeSet = w.smokeSet
        persistentSmoke = w.persistentSmoke
        jamVulnerability = w.jamVulnerability
    }

    /// The three blind arcs are 90° each (nose, beams, tail).
    public func turretCanBear(relativeBearing: Double) -> Bool {
        guard turretBlindFront || turretBlindSides || turretBlindRear else { return true }
        let twoPi = Double.pi * 2
        var a = relativeBearing.truncatingRemainder(dividingBy: twoPi)
        if a < 0 { a += twoPi }
        if a > .pi { a = twoPi - a }
        let quarter = Double.pi / 4
        if a <= quarter { return !turretBlindFront }
        if a >= .pi - quarter { return !turretBlindRear }
        return !turretBlindSides
    }

    /// The Bible doesn't say how jam types combine; this engine uses `1 - Π(1 - sᵢvᵢ)`.
    public func jamChance(against strength: [Int]) -> Double {
        var survive = 1.0
        for i in 0..<min(4, min(strength.count, jamVulnerability.count)) {
            let s = Double(max(0, min(100, strength[i]))) / 100.0
            let v = Double(max(0, min(100, jamVulnerability[i]))) / 100.0
            survive *= (1 - s * v)
        }
        return 1 - survive
    }
}

public struct WeaponSpec {
    public let id: Int
    /// `wëap.BeamWidth` is the frame delay for non-beams. Flags2 0x0001 holds frame 0 during ProxSafety, 0x0002 stops on the last frame.
    public var animFrameDelayTicks: Double = 0
    public var animFlags2: UInt16 = 0
    public let name: String
    public let shieldDamage: Double
    public let armorDamage: Double
    public let penetratesShields: Bool
    public let reloadSeconds: Double
    public let projectileSpeed: Double   // px/sec
    public let range: Double             // px
    public let accuracyRadians: Double
    public let isBeam: Bool
    public let isGuided: Bool
    public let guidance: WeaponGuidance
    public let isTurret: Bool
    public let exitType: WeaponExitType
    public let beamWidth: Double
    public let beamColor: (r: Double, g: Double, b: Double)?
    /// Beams have no sprite art: the core-to-corona gradient is the art.
    public let coronaColor: (r: Double, g: Double, b: Double)?
    public let coronaFalloff: Double
    /// `Count` frames, or `Count + 16 - CoronaFalloff` when `Decay > 0`.
    public let pulseBeamLifeSeconds: Double
    public let turnRate: Double          // rad/sec, guided munitions
    public let blastRadius: Double       // px, 0 = direct hit only
    public let ammoPerShot: Int          // 0/1 typically; drains mount ammo
    /// -999 = ship self-destructs on fire; <= -1000 = burns `abs(AmmoType+1000)/10` fuel per shot.
    public let ammoTypeRaw: Int
    public let fireSoundID: Int?
    public let explosionBoomID: Int?
    /// `ExplodType` >= 1000: impact scatters small bööms.
    public var explosionIsBig = false
    public let loopSound: Bool
    public let isPointDefense: Bool
    /// `wëap.Flags` 0x0080 inverted; guided only.
    public let vulnerableToPD: Bool
    public let ionization: Double
    /// nil = default bluish tint (`IonizeColor == 0`).
    public let ionizeColor: (r: Double, g: Double, b: Double)?
    public let cantFireWhileIonized: Bool
    public let confusedByInterference: Bool
    public let turnsAwayIfJammed: Bool
    public let proxRadius: Double
    public let proxHitAll: Bool
    public let proxSafetySeconds: Double
    public let decayPerSec: Double
    public let detonateOnExpire: Bool
    public let impact: Double
    /// Inversely proportional to shooter mass. Positive kicks back, negative pushes forward.
    public let recoil: Double
    public let graphicSpinID: Int?
    public let spinShots: Bool
    /// Stored as negative accuracy; no target lead.
    public let firesAtFixedAngle: Bool
    public let burstCount: Int
    public let burstReloadSeconds: Double
    public let submunition: Submunition?

    public let isSecondary: Bool
    /// Flag 0x0040. Otherwise copies stagger at `reload / count`.
    public let fireSimultaneously: Bool
    /// `Flags3` 0x0020: blocks all other weapons while firing or reloading.
    public let isExclusive: Bool
    public let cantRefireUntilShotEnds: Bool
    public let firesFromClosestExit: Bool
    /// PD hits a guided shot absorbs; 0 = dies to any hit.
    public let durability: Int
    /// `Flags3` 0x0001: ammo charged once per burst.
    public let oneAmmoPerBurst: Bool
    public let translucentShots: Bool

    // The original's units. `Count`: shot life in ticks, or beam life in raw calls.
    public var lifeTicks: Double = 0
    /// `Decay`: each damage drops 1 per this many ticks; 0 = none.
    public var decayTicks: Double = 0
    /// Degrees: positive spreads `rand(2s) - s`, negative fans parallel by muzzle side (WP-21).
    public var inaccuracyDegrees: Int = 0
    /// `GuidedTurn × 0.1`, degrees per tick.
    public var turnDegreesPerTick: Double = 0
    public var beamLength: Double = 0
    /// `16 - CoronaFalloff` extra fade calls when `Decay > 0`.
    public var beamFadeCalls: Int = 0
    public var hitsAnyShip = false
    public var noSubmunitionsOnExpire = false
    /// `Speed / 100`, px/tick.
    public var speedPerTick: Double = 0

    public let flags: WeaponBehaviorFlags

    public var wontFireAtFastShips: Bool { flags.wontFireAtFastShips }
    public var blastSparesPlayer: Bool { flags.blastSparesPlayer }
    public var aiWontUse: Bool { flags.aiWontUse }
    public var isPlanetTypeWeapon: Bool { flags.isPlanetTypeWeapon }
    public var disablesOnly: Bool { flags.disablesOnly }
    public var firesWhileCloaked: Bool { flags.firesWhileCloaked }
    public var tenTimesVersusAsteroids: Bool { flags.tenTimesVersusAsteroids }
    public var passesOverAsteroids: Bool { flags.passesOverAsteroids }
    public var decoyedByAsteroids: Bool { flags.decoyedByAsteroids }
    public var losesLockOffBoresight: Bool { flags.losesLockOffBoresight }
    public var mayAttackParentIfJammed: Bool { flags.mayAttackParentIfJammed }
    public var proxIgnoresAsteroids: Bool { flags.proxIgnoresAsteroids }
    public var requiresKeyCarriedAboard: Bool { flags.requiresKeyCarriedAboard }
    public var hidesAmmoCount: Bool { flags.hidesAmmoCount }
    public var hiddenWhenOutOfAmmo: Bool { flags.hiddenWhenOutOfAmmo }
    public var beamDrawsUnderShips: Bool { flags.beamDrawsUnderShips }
    public var alwaysStartsOnFirstFrame: Bool { flags.alwaysStartsOnFirstFrame }
    public var smokeSet: Int { flags.smokeSet }
    public var jamVulnerability: [Int] { flags.jamVulnerability }
    public var isJammable: Bool { flags.jamVulnerability.contains { $0 > 0 } }

    public var homes: Bool { guidance == .guided || (guidance == .unguided && isGuided) }
    public var accelerates: Bool { guidance == .rocket }
    public var selfDestructsOnFire: Bool { ammoTypeRaw == -999 }
    public var fuelPerShot: Double { ammoTypeRaw <= -1000 ? Double(abs(ammoTypeRaw + 1000)) / 10.0 : 0 }
    public var isTractorBeam: Bool { isBeam && impact < 0 }

    public init(id: Int, name: String, shieldDamage: Double, armorDamage: Double,
                reloadSeconds: Double, projectileSpeed: Double, range: Double,
                accuracyRadians: Double, isBeam: Bool, isGuided: Bool,
                turnRate: Double, blastRadius: Double, ammoPerShot: Int,
                exitType: WeaponExitType = .center,
                beamWidth: Double = 0, beamColor: (r: Double, g: Double, b: Double)? = nil,
                coronaColor: (r: Double, g: Double, b: Double)? = nil, coronaFalloff: Double = 0,
                pulseBeamLifeSeconds: Double = 0.08,
                fireSoundID: Int? = nil, explosionBoomID: Int? = nil, loopSound: Bool = false,
                isPointDefense: Bool = false, vulnerableToPD: Bool = true,
                ionization: Double = 0, ionizeColor: (r: Double, g: Double, b: Double)? = nil,
                cantFireWhileIonized: Bool = false,
                confusedByInterference: Bool = false, turnsAwayIfJammed: Bool = false,
                guidance: WeaponGuidance = .unguided, isTurret: Bool = false,
                proxRadius: Double = 0, proxHitAll: Bool = true,
                proxSafetySeconds: Double = 0, decayPerSec: Double = 0,
                detonateOnExpire: Bool = false, impact: Double = 0, recoil: Double = 0,
                graphicSpinID: Int? = nil, spinShots: Bool = false, firesAtFixedAngle: Bool = false,
                burstCount: Int = 0, burstReloadSeconds: Double = 0,
                submunition: Submunition? = nil,
                isSecondary: Bool = false, fireSimultaneously: Bool = false,
                penetratesShields: Bool = false,
                isExclusive: Bool = false, cantRefireUntilShotEnds: Bool = false,
                firesFromClosestExit: Bool = false, durability: Int = 0,
                oneAmmoPerBurst: Bool = false, translucentShots: Bool = false,
                ammoTypeRaw: Int = -1, flags: WeaponBehaviorFlags = WeaponBehaviorFlags()) {
        self.flags = flags
        self.id = id; self.name = name
        self.shieldDamage = shieldDamage; self.armorDamage = armorDamage
        self.penetratesShields = penetratesShields
        self.reloadSeconds = reloadSeconds; self.projectileSpeed = projectileSpeed
        self.range = range; self.accuracyRadians = accuracyRadians
        self.isBeam = isBeam; self.isGuided = isGuided; self.turnRate = turnRate
        self.exitType = exitType; self.beamWidth = beamWidth; self.beamColor = beamColor
        self.coronaColor = coronaColor; self.coronaFalloff = coronaFalloff
        self.pulseBeamLifeSeconds = pulseBeamLifeSeconds
        self.blastRadius = blastRadius; self.ammoPerShot = ammoPerShot
        self.fireSoundID = fireSoundID; self.explosionBoomID = explosionBoomID
        self.loopSound = loopSound
        self.isPointDefense = isPointDefense; self.vulnerableToPD = vulnerableToPD
        self.ionization = ionization; self.ionizeColor = ionizeColor
        self.cantFireWhileIonized = cantFireWhileIonized
        self.confusedByInterference = confusedByInterference; self.turnsAwayIfJammed = turnsAwayIfJammed
        self.guidance = guidance; self.isTurret = isTurret
        self.proxRadius = proxRadius; self.proxHitAll = proxHitAll
        self.proxSafetySeconds = proxSafetySeconds
        self.decayPerSec = decayPerSec; self.detonateOnExpire = detonateOnExpire
        self.impact = impact; self.recoil = recoil
        self.graphicSpinID = graphicSpinID; self.spinShots = spinShots
        self.firesAtFixedAngle = firesAtFixedAngle
        self.burstCount = burstCount; self.burstReloadSeconds = burstReloadSeconds
        self.submunition = submunition
        self.isSecondary = isSecondary; self.fireSimultaneously = fireSimultaneously
        self.isExclusive = isExclusive; self.cantRefireUntilShotEnds = cantRefireUntilShotEnds
        self.firesFromClosestExit = firesFromClosestExit; self.durability = durability
        self.oneAmmoPerBurst = oneAmmoPerBurst; self.translucentShots = translucentShots
        self.ammoTypeRaw = ammoTypeRaw
        // Hand-built specs give port units; derive the original's.
        let fps = OriginalClock.ticksPerSecond
        speedPerTick = projectileSpeed / fps
        lifeTicks = isBeam ? max(1, (pulseBeamLifeSeconds * fps).rounded())
                           : (projectileSpeed > 0 ? range / projectileSpeed * fps : 0)
        beamLength = isBeam ? range : 0
        turnDegreesPerTick = turnRate * 180 / .pi / fps
        let spread = Int((accuracyRadians * 180 / .pi).rounded())
        inaccuracyDegrees = firesAtFixedAngle ? -spread : spread
        decayTicks = decayPerSec > 0 ? fps / decayPerSec : 0
        hitsAnyShip = proxHitAll && guidance != .guided && !(guidance == .unguided && isGuided)
    }

    public init(_ w: WeapRes, tuning: CombatTuning = .default) {
        flags = WeaponBehaviorFlags(w)
        id = w.id
        name = w.name
        shieldDamage = Double(w.shieldDamage) * tuning.damageScale
        armorDamage = Double(w.armorDamage) * tuning.damageScale
        penetratesShields = w.penetratesShields
        // No floor (WP-20): Reload 0 fires on every raw call.
        reloadSeconds = Double(max(0, w.reload)) / tuning.framesPerSecond
        projectileSpeed = Double(w.speed) * tuning.unitToPxPerSec
        // Beam range is already pixels; don't apply the speed × duration scale.
        range = w.isBeam ? Double(max(0, w.beamLength))
                          : max(60, w.range * tuning.unitToPxPerSec / tuning.framesPerSecond)
        accuracyRadians = Double(w.accuracy) * .pi / 180.0
        isBeam = w.isBeam
        isGuided = w.isGuided
        guidance = w.guidance
        isTurret = w.isTurret
        proxRadius = Double(max(0, w.proxRadius))
        proxHitAll = w.proxHitAll
        proxSafetySeconds = Double(max(0, w.proxSafety)) / tuning.framesPerSecond
        // `Decay`: -1 damage every `decay` frames.
        decayPerSec = w.decay > 0 ? tuning.framesPerSecond / Double(w.decay) : 0
        detonateOnExpire = w.detonateOnExpire
        impact = Double(w.impact)
        recoil = Double(w.recoil)
        graphicSpinID = w.graphicSpinID
        spinShots = w.spinShots
        firesAtFixedAngle = w.firesAtFixedAngle
        burstCount = max(0, w.burstCount)
        burstReloadSeconds = w.burstReload > 0 ? Double(w.burstReload) / tuning.framesPerSecond : 0
        submunition = w.hasSubmunition
            ? Submunition(weaponID: w.subID, count: w.subCount,
                          thetaRadians: Double(w.subTheta) * .pi / 180.0,
                          limit: max(0, w.subLimit), ifExpire: w.subIfExpire,
                          fireAtNearest: w.subFireAtNearest)
            : nil
        // Data may leave exitType at centre (-1); pick hardpoints by guidance.
        var et = WeaponExitType(raw: w.exitType)
        if et == .center {
            if w.isBeam { et = .beam }
            else if w.isGuided { et = .guided }
            else if w.isTurret { et = .turret }
            else { et = .gun }
        }
        exitType = et
        // `BeamWidth` is really a radius; double it.
        beamWidth = Double(max(0, w.beamWidth)) * 2
        animFrameDelayTicks = Double(w.beamWidth)
        animFlags2 = w.flags2Raw
        beamColor = w.isBeam ? (Double(w.beamColor.r) / 255.0,
                                Double(w.beamColor.g) / 255.0,
                                Double(w.beamColor.b) / 255.0) : nil
        coronaColor = w.isBeam ? (Double(w.coronaColor.r) / 255.0,
                                  Double(w.coronaColor.g) / 255.0,
                                  Double(w.coronaColor.b) / 255.0) : nil
        coronaFalloff = Double(max(0, w.coronaFalloff))
        // Beam life: `Count` frames, or `Count + 16 - CoronaFalloff` when `Decay > 0`; floored so it never renders invisible.
        if w.isBeam {
            let count = Double(max(0, w.duration))
            let frames = w.decay > 0 ? (count + 16 - Double(w.coronaFalloff)) : count
            pulseBeamLifeSeconds = max(4, frames) / tuning.framesPerSecond
        } else {
            pulseBeamLifeSeconds = 0.08
        }
        turnRate = Double(w.turnRate) * 3.0 * .pi / 180.0
        blastRadius = Double(w.blastRadius)
        // Track ammo by `AmmoType`, not `MaxAmmo`: MaxAmmo 0/-1 just means the ammo outfit's Max applies.
        ammoPerShot = w.ammoType >= 0 ? 1 : 0
        isSecondary = w.firedBySecondTrigger
        fireSimultaneously = w.fireSimultaneously
        isExclusive = w.isExclusive
        cantRefireUntilShotEnds = w.cantRefireUntilShotEnds
        firesFromClosestExit = w.firesFromClosestExit
        durability = max(0, w.durability)
        oneAmmoPerBurst = w.oneAmmoPerBurst
        translucentShots = w.translucentShots
        ammoTypeRaw = w.ammoType
        fireSoundID = w.fireSoundID
        explosionBoomID = w.explosionBoomID
        explosionIsBig = w.explosionIsBig
        loopSound = w.loopSound
        isPointDefense = w.isPointDefense
        vulnerableToPD = w.vulnerableToPD
        ionization = Double(w.ionization)
        ionizeColor = w.ionizeColor.map { (Double($0.r) / 255.0, Double($0.g) / 255.0, Double($0.b) / 255.0) }
        cantFireWhileIonized = w.cantFireWhileIonized
        confusedByInterference = w.confusedByInterference
        turnsAwayIfJammed = w.turnsAwayIfJammed
        lifeTicks = Double(max(0, w.duration))
        decayTicks = Double(max(0, w.decay))
        inaccuracyDegrees = w.firesAtFixedAngle ? -w.accuracy : w.accuracy
        turnDegreesPerTick = Double(w.turnRate) * 0.1
        beamLength = Double(max(0, w.beamLength))
        beamFadeCalls = w.decay > 0 ? max(0, 16 - w.coronaFalloff) : 0
        hitsAnyShip = w.flags2Raw & 0x0008 != 0
        noSubmunitionsOnExpire = w.flags2Raw & 0x0020 != 0
        speedPerTick = Double(w.speed) / 100
    }
}

/// One shared round count per AmmoType for the player (B-3; 0x00463260, 0x00468990, 0x00455150).
public final class AmmoPool {
    public var rounds: Int
    public init(rounds: Int) { self.rounds = rounds }
}

public final class WeaponMount {
    public let spec: WeaponSpec
    public var count: Int
    public var cooldown: Double = 0      // seconds until the group can fire again
    private var ownAmmo: Int
    /// nil for mounts with their own rounds (NPCs, bays).
    public var pool: AmmoPool?
    /// -1 = unlimited.
    public var ammo: Int {
        get { pool?.rounds ?? ownAmmo }
        set { if let pool { pool.rounds = newValue } else { ownAmmo = newValue } }
    }
    public var exitCursor: Int = 0
    /// The group bursts `burstCount × count` before the long reload.
    public var burstShots: Int = 0
    /// `+0x17c`, charged by Flags3 0x0001.
    public var volleyCounter: Int = 0

    /// So a held trigger logs once, not every frame.
    private var loggedBlockReason: String?

    public init(spec: WeaponSpec, ammo: Int = -1, count: Int = 1) {
        self.spec = spec
        self.ownAmmo = ammo
        self.count = max(1, count)
        // A burst weapon waits a full BurstReload before its first burst (0x00413810, WP-20).
        if spec.burstCount > 0 { cooldown = spec.burstReloadSeconds }
    }

    public var ready: Bool { cooldown <= 0 && (ammo != 0) }

    public func tick(_ dt: Double) { if cooldown > 0 { cooldown -= dt } }

    public var perShotReload: Double {
        spec.fireSimultaneously ? spec.reloadSeconds : spec.reloadSeconds / Double(max(1, count))
    }

    /// `reloadScale` stretches the normal reload only (AI-03). Returns shots' worth of ammo/fuel spent.
    @discardableResult
    public func didFire(shots: Int, reloadScale: Double = 1) -> Int {
        let perShotReload = self.perShotReload * reloadScale
        var charged = shots
        if spec.burstCount > 0 {
            burstShots += shots
            // Flags3 0x0001 charges on every BurstCount-th volley: N staggered mounts pay N per burst, simultaneous pays N once (0x00455150).
            if spec.oneAmmoPerBurst {
                volleyCounter += 1
                charged = volleyCounter % spec.burstCount == 0 ? shots : 0
            }
            if ammo > 0, spec.ammoPerShot > 0 {
                ammo = max(0, ammo - charged * spec.ammoPerShot)
            }
            if burstShots >= spec.burstCount * max(1, count) {
                cooldown = spec.burstReloadSeconds > 0 ? spec.burstReloadSeconds : perShotReload
                burstShots = 0
                return charged
            }
            cooldown = perShotReload
            return charged
        }
        if ammo > 0, spec.ammoPerShot > 0 { ammo = max(0, ammo - shots * spec.ammoPerShot) }
        cooldown = perShotReload
        return charged
    }

    func logBlockedIfNeeded(for ship: Ship) {
        guard !ready else { loggedBlockReason = nil; return }
        let reason = ammo == 0 ? "out of ammo" : "reloading"
        guard loggedBlockReason != reason else { return }
        loggedBlockReason = reason
        let weaponName = spec.name
        Log.combat.debug("\(ship.name) [\(ship.entityID)] weapon \(weaponName) did not fire: \(reason)")
    }
}

public final class Projectile {
    public var position: Vec2
    public var velocity: Vec2
    public var life: Double              // seconds remaining
    public var shieldDamage: Double      // var: decays over the shot's life
    public var armorDamage: Double
    public let penetratesShields: Bool
    public let blastRadius: Double
    public let ownerID: Int              // entity that fired it (no self-hit)
    public let ownerGovt: Int            // faction (no friendly fire)
    public let weaponID: Int
    public var pdDurability: Int
    /// Inertialess: velocity = heading × speed.
    public let homing: Bool
    public let accelerating: Bool
    public let turnRate: Double
    public let speed: Double              // cruise / cap speed (px/sec)
    public var facing: Double             // heading, for rendering the shot sprite
    public var renderPrevPosition: Vec2
    /// Point defense tests between here and `position` at each raw call in the step.
    public var stepOrigin: Vec2
    public var targetID: Int?            // for guided/homing munitions
    /// `+0x2a`: shooter's primary target at launch, whatever the guidance.
    public var shotTargetID: Int?
    public var alive = true
    public var ionizeColor: (r: Double, g: Double, b: Double)?
    /// Co-op echo of an authority's shot: no collision or damage.
    public var visualOnly = false
    public let vulnerableToPD: Bool
    public let ionization: Double
    public let decayPerSec: Double
    public let proxRadius: Double
    public var proxSafetyRemaining: Double
    public let proxHitAll: Bool
    public let detonateOnExpire: Bool
    public let impact: Double
    public let submunition: Submunition?
    public let subDepth: Int
    public let explosionBoomID: Int?
    public let graphicSpinID: Int?
    public let spinShots: Bool
    public let translucentShots: Bool
    public let confusedByInterference: Bool
    public let turnsAwayIfJammed: Bool
    public let flags: WeaponBehaviorFlags
    /// Seeker 0x8000: a jammed seeker stops treating `ownerID` as friendly.
    public var turnedOnParent = false

    // Original per-shot state (0x0041fd30, 0x00435830, 0x00431530).

    public var guidance: WeaponGuidance = .unguided
    /// `lifeTicks` 0: only the seconds-based `life` applies (test shots).
    public var ageTicks: Double = 0
    public var lifeTicks: Double = 0
    /// Steps per raw call, wraps or holds (Flags2 0x0002); collision uses it as the mask frame (WP-17).
    public var animFrame = 0
    public var animElapsed: Double = 0
    public var animFrameDelayTicks: Double = 0
    public var animFlags2: UInt16 = 0
    /// Undecayed; splash and expiry blasts use these.
    public var baseShieldDamage: Double = 0
    public var baseArmorDamage: Double = 0
    public var decayInterval: Double = 0
    public var decayTimer: Double = 0
    public var decayPoints: Double = 0
    /// Degrees, 0 = up, clockwise.
    public var headingDegrees: Double = 0
    public var turnDegreesPerTick: Double = 0
    /// 0 normal, 1 decoyed onto `decoyRock`, 999 interference weave, 998 inert (target died).
    public var guidanceState = 0
    public var decoyRock: Asteroid?
    /// `rand(JamVuln + 1)` per channel (WP-09).
    public var jamLocks: [Int] = [0, 0, 0, 0]
    /// `rand(rating) + 1` for modes 4 and 9, else -1 (WP-26).
    public var turretRoll = -1
    public var hitsAnyShip = false
    /// Submunitions unless Flags2 0x0020; area blast only with Flags 0x8000 (WP-07, WP-08).
    public var subsOnExpire = true
    public var expiryBlast = false
    public var bigExplosion = false
    /// Mode 9: collides with homing shots only; ships only via its prox fuse (WP-14).
    public var isPointDefenseRound = false
    /// Mass + trunc(Energy / 2).
    public var pointDefenseBite: Double = 0
    public var nonLethal = false
    public var ownerLeaderID: Int?
    /// Battery shots hit only their target (WP-22).
    public var batteryTargetID: Int?

    public var decayedShieldDamage: Double { max(0, baseShieldDamage - decayPoints) }
    public var decayedArmorDamage: Double { max(0, baseArmorDamage - decayPoints) }

    public init(position: Vec2, velocity: Vec2, life: Double,
                shieldDamage: Double, armorDamage: Double, blastRadius: Double,
                ownerID: Int, ownerGovt: Int, homing: Bool, turnRate: Double,
                speed: Double, targetID: Int?, vulnerableToPD: Bool = true,
                ionization: Double = 0, accelerating: Bool = false, facing: Double = 0,
                decayPerSec: Double = 0, proxRadius: Double = 0, proxSafetyRemaining: Double = 0,
                proxHitAll: Bool = true, detonateOnExpire: Bool = false, impact: Double = 0,
                submunition: Submunition? = nil, subDepth: Int = 0,
                explosionBoomID: Int? = nil, graphicSpinID: Int? = nil, spinShots: Bool = false,
                confusedByInterference: Bool = false, turnsAwayIfJammed: Bool = false,
                penetratesShields: Bool = false, weaponID: Int = -1, pdDurability: Int = 0,
                translucentShots: Bool = false, flags: WeaponBehaviorFlags = WeaponBehaviorFlags()) {
        self.flags = flags
        self.baseShieldDamage = shieldDamage; self.baseArmorDamage = armorDamage
        self.weaponID = weaponID; self.pdDurability = pdDurability
        self.translucentShots = translucentShots
        self.confusedByInterference = confusedByInterference; self.turnsAwayIfJammed = turnsAwayIfJammed
        self.position = position; self.renderPrevPosition = position; self.stepOrigin = position
        self.velocity = velocity; self.life = life
        self.shieldDamage = shieldDamage; self.armorDamage = armorDamage
        self.penetratesShields = penetratesShields
        self.blastRadius = blastRadius; self.ownerID = ownerID; self.ownerGovt = ownerGovt
        self.homing = homing; self.turnRate = turnRate; self.speed = speed
        self.targetID = targetID
        self.ionization = ionization
        self.vulnerableToPD = vulnerableToPD
        self.accelerating = accelerating; self.facing = facing
        self.decayPerSec = decayPerSec
        self.proxRadius = proxRadius; self.proxSafetyRemaining = proxSafetyRemaining
        self.proxHitAll = proxHitAll; self.detonateOnExpire = detonateOnExpire
        self.impact = impact
        self.submunition = submunition; self.subDepth = subDepth
        self.explosionBoomID = explosionBoomID
        self.graphicSpinID = graphicSpinID; self.spinShots = spinShots
    }
}

/// `shän` exit points in unrotated sprite px: +y toward the nose (stored that way), +x right.
public struct ShipExitPoints {
    public var gun: [Vec2]
    public var turret: [Vec2]
    public var guided: [Vec2]
    public var beam: [Vec2]
    /// Unscaled, +z up the screen; empty = all zero.
    public var gunZ: [Double]
    public var turretZ: [Double]
    public var guidedZ: [Double]
    public var beamZ: [Double]
    /// x%, y% foreshortening for hulls facing screen-up / screen-down.
    public var upCompress: (x: Double, y: Double)
    public var downCompress: (x: Double, y: Double)

    public init(gun: [Vec2], turret: [Vec2], guided: [Vec2], beam: [Vec2],
                gunZ: [Double] = [], turretZ: [Double] = [], guidedZ: [Double] = [], beamZ: [Double] = [],
                upCompress: (x: Double, y: Double) = (100, 100),
                downCompress: (x: Double, y: Double) = (100, 100)) {
        self.gun = gun; self.turret = turret; self.guided = guided; self.beam = beam
        self.gunZ = gunZ; self.turretZ = turretZ; self.guidedZ = guidedZ; self.beamZ = beamZ
        self.upCompress = upCompress; self.downCompress = downCompress
    }

    public func points(for type: WeaponExitType) -> [Vec2] {
        switch type {
        case .gun: return gun
        case .turret: return turret
        case .guided: return guided
        case .beam: return beam
        case .center: return []
        }
    }

    private func zValues(for type: WeaponExitType) -> [Double] {
        switch type {
        case .gun: return gunZ
        case .turret: return turretZ
        case .guided: return guidedZ
        case .beam: return beamZ
        case .center: return []
        }
    }

    /// Falls back to `nose` px ahead when the hull has no points of that type.
    public func muzzleOffset(type: WeaponExitType, index: Int, angle: Double, nose: Double) -> Vec2 {
        let pts = points(for: type)
        let forward = Vec2.heading(angle)          // (sinθ, cosθ), +y = nose at θ=0
        guard !pts.isEmpty else { return forward * nose }
        let i = ((index % pts.count) + pts.count) % pts.count
        let local = pts[i]
        let z = zValues(for: type).indices.contains(i) ? zValues(for: type)[i] : 0
        // An unauthored hardpoint fires from hull centre, as the original (0x0046c5c0).
        if local.x == 0 && local.y == 0 { return Vec2(0, z) }
        let right = Vec2(forward.y, -forward.x)    // ship's right in world space
        var world = right * local.x + forward * local.y
        // "up" pair above hull centre on screen, else "down"; factor <= 0 reads as 1.0 (C-2).
        let up = world.y > 0
        let cx = (up ? upCompress.x : downCompress.x) / 100.0
        let cy = (up ? upCompress.y : downCompress.y) / 100.0
        world = Vec2(world.x * cx, world.y * cy)
        // +z is +y here.
        return Vec2(world.x, world.y + z)
    }
}

/// Continuous beams are recomputed off the shooter each step; pulse beams expire.
public final class ActiveBeam {
    public let shooterID: Int
    public let mountIndex: Int
    /// -1 if unknown.
    public let weaponID: Int
    public var from: Vec2
    public var to: Vec2
    public var hit: Bool
    public let continuous: Bool
    public var life: Double
    /// For fade-out; unused for continuous beams.
    public let maxLife: Double
    public let width: Double
    public let color: (r: Double, g: Double, b: Double)?
    public let coronaColor: (r: Double, g: Double, b: Double)?
    /// 0 = renderer default.
    public let coronaFalloff: Double
    /// Co-op echo: persists until the next snapshot re-seeds it.
    public var visualOnly = false

    public init(shooterID: Int, mountIndex: Int, weaponID: Int = -1, from: Vec2, to: Vec2, hit: Bool,
                continuous: Bool, life: Double, maxLife: Double? = nil, width: Double,
                color: (r: Double, g: Double, b: Double)?,
                coronaColor: (r: Double, g: Double, b: Double)? = nil, coronaFalloff: Double = 0) {
        self.shooterID = shooterID; self.mountIndex = mountIndex; self.weaponID = weaponID
        self.from = from; self.to = to; self.hit = hit
        self.continuous = continuous; self.life = life; self.maxLife = maxLife ?? life
        self.width = width; self.color = color
        self.coronaColor = coronaColor; self.coronaFalloff = coronaFalloff
    }
}

public enum WorldEvent {
    /// 0x004311f0: play unpositioned; keep `combatChatterPlaying` set until it ends.
    case combatChatter(soundID: Int)
    case debrisPuffSound(at: Vec2)
    /// `ExplodType` >= 1000 (0x004211d0).
    case areaBlast(at: Vec2, blastRadius: Int)
    /// snd 381 engaging, 380 clearing (0x004680d0 / 0x00468190, D-4).
    case playerCloakChanged(engaging: Bool)
    case weaponFired(shooterID: Int, at: Vec2, heading: Double, soundID: Int?, weaponID: Int = -1)
    /// `mountIndex` ties the shot to a `beamLoopStart` on the same mount.
    case beam(shooterID: Int, mountIndex: Int, from: Vec2, to: Vec2, hit: Bool, soundID: Int?, weaponID: Int = -1)
    case beamLoopStart(shooterID: Int, mountIndex: Int, soundID: Int?)
    case beamLoopStop(shooterID: Int, mountIndex: Int)
    case shieldHit(at: Vec2, weaponID: Int)
    case armorHit(at: Vec2, weaponID: Int)
    case explosion(at: Vec2, radius: Double, soundID: Int?, boomID: Int?)
    case asteroidDebris(at: Vec2, color: NovaColor, count: Int)
    /// cargoType 0-5; the host adds it to pilot cargo if there's room.
    case asteroidMined(cargoType: Int, quantity: Int, at: Vec2)
    case targetAcquired(entityID: Int)
    case shipDestroyed(entityID: Int, shipTypeID: Int, at: Vec2)
    case shipArrived(entityID: Int, at: Vec2, fromHyperspace: Bool)
    case shipDeparted(entityID: Int, at: Vec2, heading: Double)
    case shipLanded(entityID: Int, spobID: Int, at: Vec2)
    case shipLaunched(entityID: Int, at: Vec2)
    case shipEmergedFromGate(entityID: Int, gateSpobID: Int, at: Vec2)
    /// `flët` Quote (360 frames) or reinforcement warning (240). AI-10, AI-13.
    case overlayMessage(text: String, frames: Int)
    /// snd 150-154
    case interfaceBeep(soundID: Int)
    case shipDepartedViaGate(entityID: Int, gateSpobID: Int, at: Vec2)
    case shipDisabled(entityID: Int, at: Vec2)
    /// OS-07. For the player: STR# 2002 #288 and its sound.
    case repairSystemEngaged(entityID: Int)
    /// AI-38 (0x004192d0). A freighter takes its cargo share (host moves it, EC-21).
    case escortLeftWingDisabled(entityID: Int, freighter: Bool)
    /// STR# 2002 #127 / #128.
    case escortRejoined(entityID: Int, fighter: Bool)
    /// STR# 2002 #128 (former fighter) or #129 (captured).
    case fighterRecoveredToBay(entityID: Int, captured: Bool)
    /// The ship stays frozen until `.shipDestroyed`.
    case shipDying(entityID: Int, at: Vec2, boomID: Int?)
    case shipScanned(scannerID: Int, targetID: Int, at: Vec2)
    /// 0x00405590 (refuel) / 0x00408150 (repair).
    case assistanceDelivered(entityID: Int, refuel: Bool)
    /// `entityID` 0: the player was boarded by an NPC.
    case shipBoarded(entityID: Int, at: Vec2)
    case playerBoarded(byShipID: Int, ratio: Int)
    /// `stolenLine`: STR# 2002 #168 "Escort" or #169 "Fighter", followed by #374 "stolen!".
    case shipCapturedByNPC(entityID: Int, byShipID: Int, stolenLine: Int?)
    case shipCaptured(entityID: Int, shipTypeID: Int, at: Vec2)
    case personGrudge(personID: Int)
    case personDefeated(personID: Int)
    /// OS-02: the player may still eject until the sequence ends.
    case playerDying
    case playerDestroyed
    case playerEjected(previousShipType: Int, newShipType: Int, intoPod: Bool, wreckID: Int)
    case escapePodRespawn

    case missionShipsSpawned(missionID: Int, entityIDs: [Int])
    /// AI-14: without mïsn Flags 0x0010 the host spends these from the aux budget.
    case missionAuxShipsArrived(missionID: Int, count: Int)
    /// `byPlayer` false for NPC-vs-NPC kills. The story layer decides completion.
    case missionShipGoalReached(missionID: Int, entityID: Int, goal: MissionShipGoal, byPlayer: Bool)
    case missionShipsDespawned(missionID: Int, entityIDs: [Int])
    case missionShipLost(missionID: Int, goal: MissionShipGoal)

    case tributeRefused(spobID: Int, reason: TributeRefusal)
    case stellarDefendersLaunched(spobID: Int, count: Int, remainingPool: Int)
    /// AI-13: also sent when a ModType-44 inhibitor spends the call. The host persists the countdown.
    case reinforcementsCalled(systemID: Int, retriggerDays: Int)
    case stellarDominated(spobID: Int)
    case stellarDamaged(spobID: Int, armor: Double, maxArmor: Double)
    case stellarDestroyed(spobID: Int, at: Vec2, boomID: Int?, sparks: Bool)
}

public enum TributeRefusal: Sendable, Equatable {
    case combatRatingTooLow(required: Int)
    case noDefenseFleet
    case alreadyDominated
    case notDominatable
}

public enum TributeOutcome: Sendable, Equatable {
    case refused(TributeRefusal)
    case defending(launched: Int)
    case stillDefending
    case dominated
}
