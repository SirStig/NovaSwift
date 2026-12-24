import Foundation
import NovaSwiftKit

extension World {

    /// Original 0x00484230: `v = trunc(base / 1000) × factor` (quotient kept to 16 bits); v > 2 pays `trunc((Rand(trunc(v)) + v) × 1000)`, else `trunc(v × 1000)`.
    /// Düde Booty 0x40: hull Cost × 0.025, floor 1000. Person: Credits × 0.5, no floor. Below 1 = none.
    public static func bootyCredits(base: Int, factor: Double, floorAt1000: Bool, rand: (Int) -> Int) -> Int {
        let v = Double(Int(Int16(truncatingIfNeeded: base / 1000))) * factor
        var credits: Int
        if v > 2 {
            let n = Int(Float(v))
            credits = Int((Float(rand(n)) + Float(v)) * 1000)
        } else {
            credits = Int(v * 1000)
        }
        if floorAt1000 { credits = max(1000, credits) }
        return max(0, credits)
    }

    func assignBootyCredits(_ ship: Ship, dude: DudeRes) {
        ship.dudeBooty = Int(dude.flags)
        guard dude.flags & 0x0040 != 0, let hull = galaxy?.game.ship(ship.shipTypeID) else { return }
        ship.plunderCredits = Self.bootyCredits(base: hull.cost, factor: 0.025, floorAt1000: true) { rng.range($0) }
    }

    /// Original 0x00482940: starts at 15 + rand(26), multiplied per action (cargo 2, credits 1.25, ammo 2, fuel 1.5, truncated).
    /// The next press blows the hulk up if rand(100) <= panic.
    public struct PlunderPanic: Sendable, Equatable {
        public private(set) var panic: Int
        public private(set) var armed = false

        public enum Loot: Sendable { case cargo, credits, ammo, fuel }

        public init(rand: (Int) -> Int) { panic = 15 + rand(26) }

        public mutating func looted(_ loot: Loot) {
            let factor: Double
            switch loot {
            case .cargo, .ammo: factor = 2
            case .credits: factor = 1.25
            case .fuel: factor = 1.5
            }
            panic = Int(Double(panic) * factor)
            armed = true
        }

        public mutating func rollsSelfDestruct(rand: (Int) -> Int) -> Bool {
            defer { armed = false }
            return armed && rand(100) <= panic
        }
    }

    public func selfDestructHulk(_ shipID: Int) {
        guard let s = ship(id: shipID), s !== player, s.isAlive else { return }
        s.shield = 0
        s.armor = 0
    }

    /// Fuel units (100 = one jump): `rand(fuel / 10) × 10` of hull capacity, not current fuel (0x00484230, EC-18). Rolled once per hulk.
    public func fuelAboard(_ shipID: Int) -> Double {
        guard let s = ship(id: shipID), s !== player, s.isAlive, s.disabled else { return 0 }
        if s.plunderFuelRoll == nil {
            let capacity = galaxy?.game.ship(s.shipTypeID)?.fuelCapacity ?? 0
            s.plunderFuelRoll = capacity < 1 ? 0 : rng.range(capacity / 10) * 10
        }
        return Double(s.plunderFuelRoll ?? 0)
    }

    /// Cut to `trunc(capacity - fuel)`; spends the roll (0x00482940).
    @discardableResult
    public func takePlunderFuel(from shipID: Int) -> Double {
        let offered = Int(fuelAboard(shipID))
        guard offered >= 1, let s = ship(id: shipID) else { return 0 }
        s.plunderFuelRoll = 0
        let take = min(offered, Int(max(0, player.maxFuel - player.fuel)))
        guard take >= 1 else { return 0 }
        player.fuel += Double(take)
        return Double(take)
    }

    /// 0x00469230: needs a player bank on the same AmmoType; the first player bay met ends the scan with its own match result.
    private func plunderBankQualifies(_ bank: WeaponMount) -> Bool {
        guard bank.ammo > 0, bank.spec.guidance != .bay,
              (0...255).contains(bank.spec.ammoTypeRaw) else { return false }
        for mine in player.weapons {
            if mine.spec.guidance == .bay { return mine.spec.ammoTypeRaw == bank.spec.ammoTypeRaw }
            if mine.spec.ammoTypeRaw == bank.spec.ammoTypeRaw { return true }
        }
        return false
    }

    /// Picked at random once per hulk (0x00484230).
    private func plunderAmmoBank(_ s: Ship) -> WeaponMount? {
        if let id = s.plunderAmmoBankID {
            return s.weapons.first { $0.spec.id == id && $0.ammo > 0 }
        }
        let eligible = s.weapons.filter { plunderBankQualifies($0) }
        guard !eligible.isEmpty else { return nil }
        let pick = eligible[rng.range(eligible.count)]
        s.plunderAmmoBankID = pick.spec.id
        return pick
    }

    /// ModType 3, lowest id.
    private func plunderAmmoOutfit(for bank: WeaponMount) -> OutfRes? {
        guard let game = galaxy?.game else { return nil }
        let target = bank.spec.ammoTypeRaw + 128
        return game.outfits().sorted { $0.id < $1.id }.first {
            $0.firstSlot.type == OutfitModType.ammunition.rawValue && $0.firstSlot.value == target
        }
    }

    /// One round at a time while free mass covers the outfit's Mass and count is under Max (0x00482940).
    private func plunderAmmoRoom(bank: WeaponMount, freeMass: Int) -> Int {
        guard let outfit = plunderAmmoOutfit(for: bank),
              let mine = player.weapons.first(where: { $0.spec.ammoTypeRaw == bank.spec.ammoTypeRaw && $0.ammo >= 0 })
        else { return 0 }
        var rounds = 0, owned = mine.ammo, free = freeMass
        while rounds < bank.ammo, free >= outfit.mass,
              outfit.maxInstallable <= 0 || owned < outfit.maxInstallable {
            rounds += 1; owned += 1; free -= outfit.mass
        }
        return rounds
    }

    public func ammoAboard(_ shipID: Int, freeMass: Int = .max) -> Int {
        guard let s = ship(id: shipID), s !== player, s.isAlive, s.disabled,
              let bank = plunderAmmoBank(s) else { return 0 }
        return plunderAmmoRoom(bank: bank, freeMass: freeMass)
    }

    /// Ask before `takePlunderAmmo`: an emptied bank no longer qualifies (0x00482940).
    public func ammoPlunderOutfit(of shipID: Int) -> OutfRes? {
        guard let s = ship(id: shipID), s !== player, let bank = plunderAmmoBank(s) else { return nil }
        return plunderAmmoOutfit(for: bank)
    }

    @discardableResult
    public func takePlunderAmmo(from shipID: Int, freeMass: Int = .max) -> Int {
        guard let s = ship(id: shipID), s !== player, s.isAlive, s.disabled,
              let bank = plunderAmmoBank(s) else { return 0 }
        let take = plunderAmmoRoom(bank: bank, freeMass: freeMass)
        guard take > 0 else { return 0 }
        var credited = Set<ObjectIdentifier>()
        for mine in player.weapons where mine.spec.ammoTypeRaw == bank.spec.ammoTypeRaw && mine.ammo >= 0 {
            // Mounts sharing a pool take the credit once.
            let key = mine.pool.map(ObjectIdentifier.init) ?? ObjectIdentifier(mine)
            if credited.insert(key).inserted { mine.ammo += take }
        }
        bank.ammo -= take
        return take
    }
}

// MARK: - An NPC boarding a ship (AI-29)

extension World {

    /// 0x00412550: `trunc(boarderCrew × 100 / (victimCrew × 2))` (victimCrew >= 1), raised by boarder marines and lowered by victim's (negative ModVal), plus `10 - Rand(21)`, clamped 10-100.
    public static func npcBoardingRatio(boarderCrew: Int, boarderOddsBonus: Int,
                                        victimCrew: Int, victimOddsBonus: Int,
                                        rand: (Int) -> Int) -> Int {
        let ratio = Float(boarderCrew) * 100 / (Float(max(1, victimCrew)) * 2)
        var r = Int(ratio) + boarderOddsBonus - victimOddsBonus
        r += 10 - rand(21)
        return min(100, max(10, r))
    }

    public static func npcBoardingCreditsTaken(playerCredits: Int, ratio: Int) -> Int {
        let taken = Float(max(0, playerCredits)) * Float(ratio * 30) * 0.01 * 0.01
        return max(0, Int(taken))
    }

    /// Original: take random commodity slots, as much as fits, never more in total than the victim's capacity.
    public static func npcBoardingCargoTransfer(victimCargo: inout [Int: Int], victimCapacity: Int,
                                                boarderFree: Int, rand: (Int) -> Int) -> [Int: Int] {
        var free = boarderFree
        var aboard = min(victimCapacity, (0..<6).reduce(0) { $0 + max(0, victimCargo[$1] ?? 0) })
        var taken = 0
        var moved: [Int: Int] = [:]
        while free > 0, aboard > 0 {
            let slot = rand(6)
            let have = victimCargo[slot] ?? 0
            guard have > 0 else { continue }
            var n = min(have, free)
            if n + taken > victimCapacity { n = victimCapacity - taken }
            n = max(0, n)
            if n == 0 { break }
            victimCargo[slot] = have - n == 0 ? nil : have - n
            moved[slot, default: 0] += n
            aboard -= n; free -= n; taken += n
        }
        return moved
    }

    /// AI-29. A boarded player is left to the host (`.playerBoarded`, then `resolvePlayerBoarding`).
    /// 0x00412550 capture: non-mission NPC, ratio >= 41, `Rand(101) <= ratio × 0.5`; 150-tick coast, no shields, 2/3 armor.
    func npcBoard(_ victim: Ship, by ship: Ship) {
        guard victim.isAlive else { return }
        let ratio = Self.npcBoardingRatio(
            boarderCrew: ship.crew + ship.marineCrew, boarderOddsBonus: ship.captureOddsBonus,
            victimCrew: victim.crew + victim.marineCrew, victimOddsBonus: victim.captureOddsBonus) { rng.range($0) }
        if victim.isPlayer {
            emit(.shipBoarded(entityID: victim.entityID, at: victim.position))
            emit(.playerBoarded(byShipID: ship.entityID, ratio: ratio))
            return
        }
        var cargo = victim.cargo
        let moved = Self.npcBoardingCargoTransfer(victimCargo: &cargo, victimCapacity: victim.cargoCapacity,
                                                  boarderFree: ship.cargoFree) { rng.range($0) }
        victim.cargo = cargo
        for (slot, n) in moved.sorted(by: { $0.key < $1.key }) { ship.cargo[slot, default: 0] += n }
        victim.plunderCredits = 0

        guard victim.missionID == nil, ratio >= 41 else { return }
        guard Double(rng.range(101)) <= Double(ratio) * 0.5 else { return }
        let wasPlayers = victim.brain?.leaderID == Self.playerEntityID || victim.escortRecordID != nil
        if wasPlayers {
            for other in npcs where other.isAlive && other.currentTargetID == victim.entityID {
                other.currentTargetID = nil
                other.brain?.targetID = nil
                originalAI.standDown(other)
            }
        }
        let fighter = victim.carrierID == Self.playerEntityID
        victim.brain?.leaderID = ship.entityID
        victim.carrierID = nil
        victim.escortRecordID = nil
        victim.government = ship.government
        victim.personID = nil
        victim.personFlags = 0
        victim.shield = 0
        victim.disabled = false   // drops a held (derelict) disable; the armor decides now
        victim.armor = Double(Float(victim.maxArmor) * Float(0.66))
        originalAI.joinWing(victim, coastTicks: 150)
        emit(.shipCapturedByNPC(entityID: victim.entityID, byShipID: ship.entityID,
                                stolenLine: wasPlayers ? (fighter ? 169 : 168) : nil))
    }

    /// The caller writes the returned losses to the pilot.
    public func resolvePlayerBoarding(byShipID boarderID: Int, ratio: Int,
                                      playerCargo: [Int: Int], playerCargoCapacity: Int,
                                      playerCredits: Int) -> (cargo: [Int: Int], credits: Int) {
        guard let boarder = ship(id: boarderID) else { return ([:], 0) }
        var cargo = playerCargo
        let moved = Self.npcBoardingCargoTransfer(victimCargo: &cargo, victimCapacity: playerCargoCapacity,
                                                  boarderFree: boarder.cargoFree) { rng.range($0) }
        for (slot, n) in moved {
            boarder.cargo[slot, default: 0] += n
            player.cargo[slot] = max(0, (player.cargo[slot] ?? 0) - n)
        }
        let credits = Self.npcBoardingCreditsTaken(playerCredits: playerCredits, ratio: ratio)
        boarder.plunderCredits = max(0, boarder.plunderCredits) + credits
        return (moved, credits)
    }
}
