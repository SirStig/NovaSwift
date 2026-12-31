import Foundation
import NovaSwiftKit
import NovaSwiftEngine

/// Pilot/world rules shared by the Apple app and the Godot bridge.
public enum WorldPilotLink {


    public static func seedDiplomacy(_ dip: Diplomacy, pilot: PlayerState, game: NovaGame, systemID: Int) {
        dip.currentSystemID = systemID
        dip.game = game
        dip.seed(reputation: pilot.systemReputation ?? [:])
        // Flags 0x0100, extended to allied governments (0x0046bc90).
        dip.rankProtectedGovts = RankPrivilege.governments(with: RankPrivilege.wontAttack,
                                                           activeRanks: pilot.activeRanks, game: game)
        // Ship comm reads rank flags 0x0400 / 0x0800 (AI-42).
        dip.activeRankFlags = pilot.activeRanks.sorted()
            .compactMap { game.rank($0) }
            .filter { $0.govt >= 128 }
            .map { (govt: $0.govt, flags: $0.flags) }
    }

    public static func persSpawnEligible(_ id: Int, pilot: PlayerState, game: NovaGame) -> Bool {
        if pilot.isPersDefeated(id) { return false }
        guard let pers = game.pers(id), !pers.activeOn.isEmpty else { return true }
        return StoryEngine(game: game, player: pilot).evaluate(test: pers.activeOn)
    }

    /// Non-blank `shïp.AppearOn` must pass.
    public static func shipSpawnEligible(_ id: Int, pilot: PlayerState, game: NovaGame) -> Bool {
        guard let ship = game.ship(id), !ship.appearOn.isEmpty else { return true }
        return StoryEngine(game: game, player: pilot).evaluate(test: ship.appearOn)
    }

    public static func persBoardingOffer(_ personID: Int, pilot: PlayerState, game: NovaGame) -> Int? {
        guard let pers = game.pers(personID), pers.offerMissionOnBoard else { return nil }
        return PersEncounter.offeredMission(pers, player: pilot, game: game,
                                            engine: StoryEngine(game: game, player: pilot), boarding: true)
    }

    public static func missionBoarding(_ id: Int, pilot: PlayerState, game: NovaGame) -> World.MissionBoarding {
        guard let am = pilot.activeMission(id), !am.isFailed, let m = game.mission(id) else { return .plunder }
        let qty = am.resolvedCargoQty ?? 0
        if m.cargoPickup == .onSpecialShip, qty > 0,
           StoryEngine(game: game, player: pilot).freeCargoSpace() < qty { return .noRoom }
        return .board
    }

    public static func worldSeed(systemID: Int, day: Int) -> UInt64 { GameSession.worldSeed(systemID: systemID, day: day) }

    /// `pilot` is read live during spawns. `liveCargo`: the ship's hold, for frontends that sync pilot cargo only at spaceports.
    public static func configure(world w: World, game: NovaGame, pilot: @escaping () -> PlayerState,
                                 liveCargo: Bool = true) {
        let p = pilot()
        w.strictPlay = p.isStrictPlay
        w.playerCombatRating = p.combatRating
        w.playerPersGrudges = p.persGrudges ?? []
        w.persSpawnEligible = { persSpawnEligible($0, pilot: pilot(), game: game) }
        w.shipSpawnEligible = { shipSpawnEligible($0, pilot: pilot(), game: game) }
        w.missionBoardStandsDown = { game.mission($0)?.boardingStandsDown ?? false }
        w.missionBoardTransfersFuel = { game.mission($0)?.costsJumpOfFuel ?? false }
        w.stellarArmor = p.stellarStrengthLeft ?? [:]
        w.playerHoldHasRoom = { [weak w] in
            guard let w, let galaxy = w.galaxy else { return false }
            var held = pilot()
            if liveCargo { held.cargo = w.player.cargo }
            return PilotEconomy.cargoFree(held, galaxy: galaxy) > 0
        }
    }

    public static func applyDefenseState(world w: World, game: NovaGame, pilot p: PlayerState, systemID: Int,
                                         escortOrdersChanged: (([Int]) -> Void)?) {
        w.pilotName = p.pilotName
        w.playerShipName = p.shipAddressName(game: game)
        var mask: UInt16 = 0
        for am in p.activeMissions where am.isCarryingCargo {
            mask |= UInt16(truncatingIfNeeded: game.mission(am.missionID)?.scanMask ?? 0)
        }
        w.missionCargoScanMask = mask
        if let saved = p.escortCategoryOrders { w.originalAI.restoreCategoryCommand(saved) }
        w.originalAI.onCategoryCommandChanged = escortOrdersChanged
        w.stellarGarrisons = p.stellarGarrisons ?? [:]
        w.spawner?.holdReinforcements(retriggerDaysLeft: (p.reinforcementRetriggerDays ?? [:])[systemID] ?? 0)
    }


    /// Safe to call any time: drains return only what accrued since last.
    public static func syncLive(world: World, game: NovaGame, pilot: inout PlayerState) {
        FlightComm.syncStanding(world: world, game: game, pilot: &pilot)
        let armor = world.stellarArmor
        if !armor.isEmpty {
            var left = pilot.stellarStrengthLeft ?? [:]
            for (id, value) in armor where !pilot.isStellarDestroyed(id) && value >= 0 { left[id] = value }
            pilot.stellarStrengthLeft = left
        }
        let snapshot = world.garrisonSnapshot()
        if !snapshot.isEmpty {
            var garrisons = pilot.stellarGarrisons ?? [:]
            for (spobID, count) in snapshot { garrisons[spobID] = count }
            pilot.stellarGarrisons = garrisons.isEmpty ? nil : garrisons
        }
    }

    public static func foldStanding(_ dip: Diplomacy, game: NovaGame, pilot: inout PlayerState) {
        pilot.applyReputationDelta(dip.consumeReputationDelta())
        for crime in dip.consumeCrimeEvents() {
            pilot.revokeRanks(forCrime: crime.kind, against: crime.victim, game: game)
        }
        let delta = dip.consumeCombatRatingDelta()
        if delta != 0 { pilot.combatRating = CombatRatingRule.fold(pilot.combatRating, adding: delta) }
    }

    @discardableResult
    public static func note(event: WorldEvent, pilot: inout PlayerState) -> Bool {
        switch event {
        case let .personGrudge(pid):
            pilot.recordPersGrudge(pid)
            return true
        case let .personDefeated(pid):
            pilot.recordPersDefeated(pid)
            return true
        case let .reinforcementsCalled(systemID, days):
            var delays = pilot.reinforcementRetriggerDays ?? [:]
            delays[systemID] = max(delays[systemID] ?? 0, days)
            pilot.reinforcementRetriggerDays = delays
            return true
        default:
            return false
        }
    }

    public static func collectMined(cargoType: Int, quantity: Int, pilot: inout PlayerState,
                                    galaxy: Galaxy) -> (stowed: Int, name: String)? {
        guard let commodity = Commodity.standard(cargoID: cargoType) else { return nil }
        let stowed = PilotEconomy.collectCargo(&pilot, id: cargoType, tons: quantity, galaxy: galaxy)
        guard stowed > 0 else { return nil }
        return (stowed, galaxy.game.commodityName(commodity))
    }

    /// 0x00412550. Caller sounds snd 151.
    public static func resolveBoarding(world: World, game: NovaGame, boarderID: Int, ratio: Int,
                                       cargo: inout [Int: Int], credits: inout Int) -> String? {
        let loss = world.resolvePlayerBoarding(byShipID: boarderID, ratio: ratio, playerCargo: cargo,
                                               playerCargoCapacity: world.player.cargoCapacity,
                                               playerCredits: credits)
        for (commodity, tons) in loss.cargo {
            let left = (cargo[commodity] ?? 0) - tons
            cargo[commodity] = left > 0 ? left : nil
        }
        credits = max(0, credits - loss.credits)
        return OriginalText(game: game).playerBoardedLine(tons: loss.cargo.values.reduce(0, +), credits: loss.credits)
    }
}


/// Fuse starts at `rand(100)` and counts 30 Hz ticks to 300 (0x0044b3d4). ModType 47 is lethal with no pod.
/// ModType 50 drops all units, plays impact `ModVal - 128`, deals armor-only `armor + rand(armor × 0.5 + 1)`.
public enum HazardOutfits {
    public enum Outcome: Equatable, Sendable {
        case none
        case detonated(line: String, outfitID: Int)
        /// STR# 2002 #39-#41, 0x190 raw calls.
        case nonlethal(outfitID: Int, boomID: Int?, line: String)
    }

    /// 0x0046d4b0: lethal wins; else lowest outfit id.
    static func activeBomb(pilot: PlayerState, game: NovaGame) -> (OutfRes, Int, Bool)? {
        var nonlethal: (OutfRes, Int, Bool)?
        for oid in pilot.outfits.filter({ $0.value > 0 }).keys.sorted() {
            guard let o = game.outfit(oid) else { continue }
            for (type, value) in o.modifiers {
                if type == .bomb { return (o, value, true) }
                if type == .nonlethalBomb, nonlethal == nil { nonlethal = (o, value, false) }
            }
        }
        return nonlethal
    }

    /// 0x0046d4b0: every recompute (buy, sell, launch, jump, board) reseeds the fuse.
    public static func recompute(fuse: inout Int?, pilot: PlayerState, game: NovaGame,
                                 rand: (Int) -> Int = { Int.random(in: 0..<$0) }) {
        fuse = activeBomb(pilot: pilot, game: game) == nil ? nil : rand(100)
    }

    public static func tick(fuse: inout Int?, pilot: inout PlayerState, ship: Ship?, game: NovaGame,
                            rand: (Int) -> Int = { Int.random(in: 0..<$0) }) -> Outcome {
        guard let (outfit, value, lethal) = activeBomb(pilot: pilot, game: game) else { fuse = nil; return .none }
        guard let f = fuse else { fuse = rand(100); return .none }
        guard f >= 300 else { fuse = f + 1; return .none }
        fuse = nil
        guard let ship, ship.isAlive else { return .none }
        if lethal {
            let line = value >= 0 ? game.descText(value)
                : (game.stringList(2002)?.string(at: 38) ?? "A bomb has exploded onboard your ship!")
            ship.hasEscapePod = false
            ship.hasAutoEject = false
            _ = ship.applyDamage(shield: 1_000_000, armor: 1_000_000, piercing: true)
            return .detonated(line: line, outfitID: outfit.id)
        }
        let thrown = pilot.outfits[outfit.id] ?? 1
        pilot.outfits[outfit.id] = nil
        let base = Double(game.ship(pilot.shipType)?.armor ?? 0)
        let damage = base + Double(rand(max(1, Int(base * 0.5 + 1))))
        _ = ship.applyDamage(shield: 0, armor: damage, piercing: true)
        return .nonlethal(outfitID: outfit.id, boomID: value >= 128 ? value - 128 : nil,
                          line: OriginalText(game: game).bombExploded(
                            count: thrown, singular: outfit.lowercaseDisplayName,
                            plural: outfit.lowercasePluralDisplayName))
    }
}

extension OriginalText {
    /// 0x00412550: STR# 2002 #391, #373, #392, #374.
    public func playerBoardedLine(tons: Int, credits: Int) -> String? {
        guard tons > 0 || credits > 0 else { return nil }
        let list = game.stringList(2002)
        func s(_ i: Int) -> String { list?.string(at: i) ?? "" }
        var parts: [String] = []
        if tons > 0 {
            parts += ["\(tons)", tons == 1 ? "ton" : "tons", s(391), s(373)]
            if credits > 0 { parts.append(s(392)) }
        }
        if credits > 0 { parts += ["\(credits)", credits < 2 ? "credit" : "credits"] }
        parts.append(s(374))
        return parts.filter { !$0.isEmpty }.joined(separator: " ")
    }
}


extension World {
    /// FL-23, STR# 2002 #160-163; classes with Flags2 0x0010 excluded. Consumes one rng draw.
    public func strandedFighterWarning(game: NovaGame) -> String? {
        let stranded = npcs.filter { f in
            guard f.carrierID == World.playerEntityID, f.isAlive, !f.disabled,
                  f.fuel < ShipFuel.perJump else { return false }
            return (game.ship(f.shipTypeID)?.flags2 ?? 0) & 0x0010 == 0
        }
        guard let last = stranded.last else { return nil }
        let entry = (stranded.count == 1 ? 160 : 162) + rng.range(2)
        guard let line = game.stringList(2002)?.string(at: entry) else { return nil }
        let name = game.ship(last.shipTypeID)?.displayName ?? last.name
        return "\(name): \(line)"
    }
}
