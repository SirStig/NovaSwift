import Foundation
import NovaSwiftKit

extension World {


    /// 0x00468990
    func canFireBank(_ ship: Ship, _ mount: WeaponMount) -> Bool { ship.canFireBank(mount) }

    /// 0x0046f2c0: rounds or fuel shots left.
    func volleyAllowance(_ ship: Ship, _ mount: WeaponMount) -> Int {
        let spec = mount.spec
        if spec.fuelPerShot > 0 { return Int((ship.fuel / spec.fuelPerShot).rounded(.towardZero)) }
        if spec.ammoPerShot > 0, mount.ammo >= 0 { return mount.ammo / spec.ammoPerShot }
        return .max
    }

    /// 0x00422210: half of Energy + Mass of live shots aimed at it, in a truncating 16-bit counter.
    func inboundThreat(on target: Ship) -> Int {
        var total: Int16 = 0
        for p in projectiles where p.alive && !p.visualOnly && p.life > 0
            && p.shotTargetID == target.entityID && p.guidanceState == 0 {
            let raw = Double(total) + (p.baseShieldDamage + p.baseArmorDamage) * 0.5
            total = Int16(truncatingIfNeeded: Int(raw.rounded(.towardZero)))
        }
        return Int(total)
    }

    /// 0x004221d0
    func inboundThreatExceedsDefenses(_ target: Ship) -> Bool {
        Double(inboundThreat(on: target)) >= (target.shield + target.armor) * 1.05
    }

    /// 0x004138a0. Fuel banks compare against unscaled `|AmmoType| - 1000`.
    /// 2 = nothing armed or all dry, 1 = only free banks left, 0 otherwise.
    func ammoReadiness(_ ship: Ship) -> Int {
        var armed = 0, usable = 0, dry = 0
        for mount in ship.weapons where mount.count > 0 {
            armed += 1
            let t = mount.spec.ammoTypeRaw
            guard t >= 0 || t < -1000 else { continue }
            usable += 1
            if t < 0 {
                if ship.fuel < Double(abs(t) - 1000) { dry += 1 }
            } else if mount.spec.guidance == .bay {
                if (ship.fighterBays.first { $0.spec.bayWeaponID == mount.spec.id }?.docked ?? mount.ammo) < 1 { dry += 1 }
            } else if mount.ammo == 0 {
                dry += 1
            }
        }
        if armed == 0 { return 2 }
        if dry > 0 && dry == armed { return 2 }
        if dry > 0 && dry == usable { return 1 }
        return 0
    }

    /// 0x0046cec0: beam length, range for guns, × 0.85 homing, × 0.5 rockets. Rear quadrant counts 0 (original tests mode 7 twice). Cap 0x7fff.
    func maxWeaponRange(_ ship: Ship) -> Int {
        var best = 0
        for mount in ship.weapons where mount.count > 0 && canFireBank(ship, mount) {
            let spec = mount.spec
            let r: Int
            switch spec.guidance {
            case .beam, .beamTurret: r = Int(spec.beamLength)
            case .unguided, .turret, .frontQuadrant: r = Int(Float(spec.range).rounded(.towardZero))
            case .guided: r = Int((Float(spec.range) * 0.85).rounded(.towardZero))
            case .rocket: r = Int((Float(spec.range) * 0.5).rounded(.towardZero))
            default: r = 0
            }
            best = max(best, r)
        }
        return min(best, 0x7fff)
    }

    /// 0x00411600: stock weapons below guidance 9; `BeamLength + 32` or `trunc(range + 32)`.
    func withinStockWeaponRange(_ ship: Ship, of target: Ship) -> Bool {
        let dx = abs(ship.position.x - target.position.x), dy = abs(ship.position.y - target.position.y)
        var specs: [WeaponSpec] = []
        if let res = galaxy?.game.ship(ship.shipTypeID) {
            specs = res.weapons.filter { $0.count > 0 }.compactMap { galaxy?.weaponSpec($0.id) }
        } else {
            specs = ship.weapons.map(\.spec)
        }
        return specs.contains { spec in
            spec.guidance.rawValue < 9 && Self.npcWithinRange(spec, dx: dx, dy: dy)
        }
    }

    // MARK: Combat chatter (0x00426ce0 / 0x004311f0 / 0x004313c0)

    var combatChatterIdle: Bool { pendingChatter == nil && !combatChatterPlaying }

    /// One pending line, replaced by later calls. `govt` -1 = none, `voice` 0/1.
    public func queueCombatChatter(category: Int, govt: Int, voice: Int) {
        pendingChatter = (category, govt, voice)
    }

    public func cancelCombatChatter() { pendingChatter = nil }

    /// `snd 1000 + 100 × VoiceType + 10 × category + variant`; voice 0/1 takes every other variant (`2 × Rand(N/2) + voice`), else `Rand(N)`.
    func updateCombatChatter() {
        guard let line = pendingChatter, !combatChatterPlaying else { return }
        pendingChatter = nil
        guard (0..<3).contains(line.category) else { return }
        let voiceSet = line.govt >= govtResourceBase ? (govtRes(line.govt)?.voiceSet ?? 0) : 0
        guard voiceSet >= 0 else { return }
        let base = 1000 + voiceSet * 100 + line.category * 10
        let n = chatterBankSize(base)
        guard n > 0 else { return }
        let variant: Int
        if line.voice < 0 || line.voice > 1 || n % 2 != 0 {
            variant = rng.range(n)
        } else if n == 2 {
            variant = line.voice
        } else {
            variant = rng.range(n / 2) * 2 + line.voice
        }
        combatChatterPlaying = true
        emit(.combatChatter(soundID: base + variant))
    }

    /// At most 9 (0x004b0740).
    func chatterBankSize(_ base: Int) -> Int {
        guard let game = galaxy?.game else { return 0 }
        var n = 0
        while n < 9, game.resources.resource(NovaType.snd, base + n) != nil { n += 1 }
        return n
    }
}
