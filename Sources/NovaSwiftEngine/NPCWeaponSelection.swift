import Foundation
import NovaSwiftKit

// AI-02: an NPC fires one selected bank (0x00414550); turrets have their own selector (0x0040ce00).
extension World {

    func npcSelectedMounts(for ship: Ship, target: Ship?) -> Set<Int> {
        guard let target else {
            // 0x0040d910
            return Set([npcGeneralBank(for: ship)].compactMap { $0 })
        }
        var picked: Set<Int> = []
        if let bank = npcGuidedBank(for: ship, target: target)
            ?? npcDirectFireBank(for: ship, target: target, allowGuided: false) {
            picked.insert(bank)
        }
        if let turret = npcTurretBank(for: ship, target: target) { picked.insert(turret) }
        return picked
    }

    /// 0x0040d910: last ready bank that isn't a beam, turreted beam or mode >= 8.
    func npcGeneralBank(for ship: Ship) -> Int? {
        ship.weapons.indices.last { i in
            let s = ship.weapons[i].spec
            return ship.weapons[i].ready && s.guidance.rawValue < 8
                && s.guidance != .beam && s.guidance != .beamTurret
        }
    }

    /// 0x0040d7e0: most armor damage (>= 1) among ready unguided/beam/rocket non-planet-type banks. No range test. The port skips the wëap Flags 0x0001 hull pairing.
    func npcUnguidedBank(for ship: Ship, target: Ship?) -> Int? {
        var best: (index: Int, value: Double)?
        for (i, mount) in ship.weapons.enumerated() {
            let spec = mount.spec
            switch spec.guidance {
            case .unguided, .beam, .rocket: break
            case .frontQuadrant where target == nil: break
            default: continue
            }
            guard mount.ready, !spec.isPlanetTypeWeapon else { continue }
            let mass = max(1, spec.armorDamage)
            if best == nil || mass > best!.value { best = (i, mass) }
        }
        return best?.index
    }

    /// 0x0040d220: nothing if inbound shots already suffice (#6); else first homing bank that can track (0x00463dc0) and fire, `dist² × 0.95 <= range²`.
    func npcGuidedBank(for ship: Ship, target: Ship) -> Int? {
        if inboundThreatExceedsDefenses(target) { return nil }
        let d = target.position - ship.position
        let distSq = d.x * d.x + d.y * d.y
        // Truncated to whole degrees per tick (B-8).
        let targetTurn = Int(target.stats.turnRate * 180 / .pi / OriginalClock.ticksPerSecond)
        for (i, mount) in ship.weapons.enumerated() where mount.spec.guidance == .guided {
            let spec = mount.spec
            let tracks = targetTurn <= 3
                || (!spec.wontFireAtFastShips && spec.turnRate * 180 / .pi / 30 > 2)
            guard tracks, spec.isPlanetTypeWeapon == target.isPlanetTypeShip,
                  canFireBank(ship, mount), distSq * 0.95 <= spec.range * spec.range else { continue }
            return mount.ready ? i : nil
        }
        return nil
    }

    /// 0x0040d470: most shield damage while shields are up, else armor. Blast rockets need 2.5 × radius; retries with homing if no non-guided bank.
    func npcDirectFireBank(for ship: Ship, target: Ship, allowGuided: Bool) -> Int? {
        var hasNonGuided = false
        var bestMass: (index: Int, value: Double)?
        var bestEnergy: (index: Int, value: Double)?
        let dx = abs(target.position.x - ship.position.x), dy = abs(target.position.y - ship.position.y)
        for (i, mount) in ship.weapons.enumerated() {
            let spec = mount.spec
            switch spec.guidance {
            case .unguided, .beam, .rocket: break
            case .guided where allowGuided: break
            default: continue
            }
            guard spec.isPlanetTypeWeapon == target.isPlanetTypeShip, mount.ammo != 0 else { continue }
            if spec.guidance != .guided { hasNonGuided = true }
            guard mount.cooldown <= 0, Self.npcWithinRange(spec, dx: dx, dy: dy) else { continue }
            if spec.guidance == .rocket, spec.blastRadius > 0 {
                let clearance = spec.blastRadius * 2.5
                guard clearance <= dx, clearance <= dy else { continue }
            }
            let mass = max(1, spec.armorDamage), energy = max(1, spec.shieldDamage)
            if bestMass == nil || mass > bestMass!.value { bestMass = (i, mass) }
            if bestEnergy == nil || energy > bestEnergy!.value { bestEnergy = (i, energy) }
        }
        if let pick = (target.shield >= 0 ? bestEnergy : bestMass)?.index { return pick }
        if !hasNonGuided && !allowGuided { return npcDirectFireBank(for: ship, target: target, allowGuided: true) }
        return nil
    }

    /// 0x0040ce00: in-range turret/quadrant bank, most shield damage while shields up, else armor.
    func npcTurretBank(for ship: Ship, target: Ship) -> Int? {
        let dx = abs(target.position.x - ship.position.x), dy = abs(target.position.y - ship.position.y)
        var best: (index: Int, value: Double)?
        for (i, mount) in ship.weapons.enumerated() {
            let spec = mount.spec
            switch spec.guidance {
            case .turret, .beamTurret, .frontQuadrant, .rearQuadrant: break
            default: continue
            }
            guard mount.ready, spec.isPlanetTypeWeapon == target.isPlanetTypeShip,
                  Self.npcWithinRange(spec, dx: dx, dy: dy) else { continue }
            let value = target.shield >= 0 ? max(1, spec.shieldDamage) : max(1, spec.armorDamage)
            if best == nil || value > best!.value { best = (i, value) }
        }
        return best?.index
    }

    /// Range + 32 px (`BeamLength` for beams).
    static func npcWithinRange(_ spec: WeaponSpec, dx: Double, dy: Double) -> Bool {
        let fx = dx.rounded(.down), fy = dy.rounded(.down)
        let reach = spec.guidance == .beam || spec.guidance == .beamTurret
            ? spec.beamLength + 32 : (spec.range + 32).rounded(.down)
        return fx * fx + fy * fy <= reach * reach
    }
}
