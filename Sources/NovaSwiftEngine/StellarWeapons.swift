import Foundation
import NovaSwiftKit

// `spöb.Weapon`: a stationary turret firing on ships hostile to the stellar's government.
extension World {

    /// Synthetic per-stellar owner id; ship ids count up from 0 so it never matches one.
    public static func stellarShooterID(forSpob spobID: Int) -> Int { -10_000 - spobID }

    func updateStellarWeapons(_ dt: Double) {
        for body in systemContext.bodies {
            guard let spec = body.defenseWeapon else { continue }
            let mount: WeaponMount
            if let existing = stellarWeaponMounts[body.id] {
                mount = existing
            } else {
                mount = WeaponMount(spec: spec, ammo: -1, count: 1)
                stellarWeaponMounts[body.id] = mount
            }
            mount.tick(dt)
            guard mount.ready else { continue }
            guard let target = stellarWeaponTarget(for: body, range: spec.range) else { continue }
            fireStellarWeapon(from: body, spec: spec, mount: mount, at: target)
        }
    }

    /// Player fleet: hostile during a tribute fight, after provocation or on legal record; never once dominated. NPCs: governments at war.
    /// `Flags2` 0x0200 limits this to tribute or provocation.
    private func stellarWeaponTarget(for body: StellarBody, range: Double) -> Ship? {
        let contested = stellarDefenses[body.id] != nil
        let provoked = contested || provokedGovernments.contains(body.government)
        let playerHostile = !dominatedStellars.contains(body.id)
            && (provoked || (!body.firesOnlyWhenProvoked
                             && (diplomacy?.stellarBatteriesTargetPlayer(
                                    stellarGovt: body.government,
                                    playerHullGovt: player.inherentCombatGovt) ?? false)))
        var best: Ship?
        var bestD = range
        // Only disable-only or massless weapons skip disabled hulls (0x0042d890).
        let skipsDisabled = body.defenseWeapon.map { $0.disablesOnly || $0.armorDamage <= 0 } ?? true
        for ship in allShips where ship.isAlive && !(skipsDisabled && ship.disabled)
            && !ship.isEffectivelyCloaked {
            let hostile: Bool
            if isPlayerFleetMember(ship.entityID) {
                hostile = playerHostile
            } else if body.firesOnlyWhenProvoked {
                hostile = false   // holds fire on NPC wars entirely
            } else {
                hostile = diplomacy?.areEnemies(body.government, ship.government) ?? false
            }
            guard hostile else { continue }
            // 0x004629e0
            if !ship.isPlayer, originalAI.record(for: ship.entityID)?.state == OriginalAIState.arrival { continue }
            let d = (ship.position - body.position).length
            if d <= bestD { bestD = d; best = ship }
        }
        return best
    }

    /// 0x0042d890: ownerless shot from the centre, one-step lead (0x0043ba30), can hit only `target`.
    private func fireStellarWeapon(from body: StellarBody, spec: WeaponSpec,
                                   mount: WeaponMount, at target: Ship) {
        let shooterID = World.stellarShooterID(forSpob: body.id)
        var aim = leadAngle(from: body.position, shooterVel: Vec2(), target: target,
                            shotSpeed: spec.projectileSpeed, instantHit: spec.isBeam)
        if spec.inaccuracyDegrees > 0 {
            aim += Double(rng.range(2 * spec.inaccuracyDegrees) - spec.inaccuracyDegrees) * .pi / 180
        }
        let dir = Vec2.heading(aim)
        let muzzle = body.position

        if spec.isBeam {
            let cast = beamCast(from: muzzle, dir: dir, range: spec.beamLength,
                                ownerID: shooterID, ownerGovt: body.government)
            let struck = cast.hitShip.flatMap { $0.entityID == target.entityID ? $0 : nil }
            if let h = struck {
                applyHit(to: h, shield: spec.shieldDamage, armor: spec.armorDamage,
                         ownerID: shooterID, ionization: spec.ionization,
                         ionizeColor: spec.ionizeColor, piercing: spec.penetratesShields,
                         weaponID: spec.id, disablesOnly: spec.disablesOnly,
                         impact: spec.impact, impactFrom: muzzle)
            }
            let hit = struck != nil
            let end = hit ? cast.end : muzzle + dir * spec.beamLength
            if let existing = activeBeams.first(where: {
                $0.shooterID == shooterID && $0.mountIndex == 0 && !$0.continuous }) {
                existing.from = muzzle; existing.to = end; existing.hit = hit
                existing.life = existing.maxLife
            } else {
                activeBeams.append(ActiveBeam(shooterID: shooterID, mountIndex: 0,
                                              weaponID: spec.id, from: muzzle, to: end,
                                              hit: hit, continuous: false,
                                              life: spec.pulseBeamLifeSeconds,
                                              width: spec.beamWidth, color: spec.beamColor,
                                              coronaColor: spec.coronaColor,
                                              coronaFalloff: spec.coronaFalloff))
            }
            emit(.beam(shooterID: shooterID, mountIndex: 0, from: muzzle, to: end,
                       hit: hit, soundID: spec.fireSoundID, weaponID: spec.id))
        } else {
            let shot = spawnProjectile(spec: spec, muzzle: muzzle, aim: aim,
                                       ownerID: shooterID, ownerGovt: body.government,
                                       ownerVelocity: Vec2(),
                                       targetID: spec.homes ? target.entityID : nil, subDepth: 0)
            shot.batteryTargetID = target.entityID
            emit(.weaponFired(shooterID: shooterID, at: muzzle, heading: aim,
                              soundID: spec.fireSoundID, weaponID: spec.id))
        }
        mount.didFire(shots: 1)
    }
}

// MARK: - Destroyable stellars (`spöb.Strength` / `Explosion` / `DeadTime`)
// Stock stellars have `Strength` > 0; what protects them is that only planet-type weapons (`wëap.Flags2` 0x0400) can hit.
// `stepProjectiles` and `beamCast` must enforce this.
extension World {

    var destroyableStellars: [StellarBody] {
        systemContext.bodies.filter { $0.isDestroyable && !stellarsDestroyedThisSession.contains($0.id) }
    }

    func stellarArmorRemaining(_ body: StellarBody) -> Double {
        stellarArmor[body.id] ?? body.strength
    }

    /// Shield + armor damage share one pool. A player kill gives the govt ten kill events (OS-13; 0x00437e20).
    @discardableResult
    func applyStellarHit(_ body: StellarBody, shield: Double, armor: Double, ownerID: Int = -1) -> Bool {
        guard body.isDestroyable, !stellarsDestroyedThisSession.contains(body.id) else { return false }
        // Destroyed once below zero (0x00437e20).
        let remaining = stellarArmorRemaining(body) - (shield + armor)
        stellarArmor[body.id] = remaining
        emit(.stellarDamaged(spobID: body.id, armor: max(0, remaining), maxArmor: body.strength))
        guard remaining < 0 else { return false }
        stellarsDestroyedThisSession.insert(body.id)
        emit(.stellarDestroyed(spobID: body.id, at: body.position,
                               boomID: body.explosionBoomID, sparks: body.explosionHasSparks))
        stellarWeaponMounts[body.id] = nil
        stellarDefenses[body.id] = nil
        if ownerID == 0 {
            for _ in 0..<10 { diplomacy?.recordCrime(.kill, against: body.government) }
        }
        Log.combat.notice("Stellar \(body.id, privacy: .public) destroyed by weapon fire")
        return true
    }

    func destroyableStellarHit(from: Vec2, to: Vec2, reach: Double) -> StellarBody? {
        for body in destroyableStellars
        where Self.segmentPointDistance(from, to, body.position) <= body.radius + reach {
            return body
        }
        return nil
    }
}
