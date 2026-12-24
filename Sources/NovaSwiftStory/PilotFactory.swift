import Foundation
import NovaSwiftKit

public enum PilotFactory {

    public static let maxNameLength = 24

    /// 0x00489d70: STR# 128 #1-3 name, #4-6 nickname, #7-9 ship.
    public static func defaultName(_ field: NameField, game: NovaGame) -> String {
        let base: Int
        switch field {
        case .pilot: base = 1
        case .nickname: base = 4
        case .ship: base = 7
        }
        return game.stringList(128)?.string(at: base + Int.random(in: 0..<3)) ?? ""
    }

    public enum NameField { case pilot, nickname, ship }

    /// 0x00489d70, 0x00492f30: long name (shïp +0x62e), else class name.
    public static func christenHull(_ ship: ShipRes) -> String {
        let long = ship.longName.novaDisplayName
        return long.isEmpty ? ship.displayName : long
    }

    /// STR# 2002 #121 has no trailing space.
    public static func christenPrompt(hull: String, game: NovaGame) -> String {
        let prompt = game.stringList(2002)?.string(at: 121) ?? ""
        return prompt + " " + hull + ": "
    }

    public static func shipNamePrompt(scenario: CharRes, game: NovaGame) -> String {
        let hull = game.ship(scenario.shipID).map(christenHull) ?? ""
        return christenPrompt(hull: hull, game: game)
    }

    /// STR# 2002 #120, not #121 (0x00492f30).
    public static func purchasePrompt(_ ship: ShipRes, game: NovaGame) -> String {
        (game.stringList(2002)?.string(at: 120) ?? "") + " " + christenHull(ship) + ": "
    }

    /// Class name (+0x6c), not long name, plus three digits 1-9 (0x00492f30).
    public static func purchaseSuggestedName(_ ship: ShipRes) -> String {
        let suffix = (0..<3).map { _ in String(Int.random(in: 1...9)) }.joined()
        return ship.displayName + " " + suffix
    }

    /// nil `seed` = system RNG; a fixed default would give every pilot the same start system.
    public static func make(name: String, isMale: Bool, scenario: CharRes,
                            game: NovaGame, seed: UInt64? = nil,
                            nickname: String = "", shipName chosenShipName: String? = nil) -> PlayerState {
        Log.pilot.notice("PilotFactory.make: creating pilot \"\(name, privacy: .public)\" from scenario \(scenario.id) (\"\(scenario.displayName, privacy: .public)\")")
        let resolvedSeed = seed ?? UInt64.random(in: .min ... .max)
        var rng = StoryRNG(seed: resolvedSeed)

        let system: Int
        if !scenario.startSystems.isEmpty {
            system = scenario.startSystems[rng.int(scenario.startSystems.count)]
        } else if let fallback = game.startingSystem()?.id {
            system = fallback
        } else {
            Log.pilot.error("PilotFactory.make: scenario \(scenario.id) has no start systems and game data has no starting system; falling back to hardcoded system 128")
            system = 128
        }

        let shipID: Int
        if scenario.shipID >= 128 {
            shipID = scenario.shipID
        } else if let fallback = game.ships().first?.id {
            Log.pilot.error("PilotFactory.make: scenario \(scenario.id) has invalid shipID \(scenario.shipID); falling back to first available ship \(fallback)")
            shipID = fallback
        } else {
            Log.pilot.error("PilotFactory.make: scenario \(scenario.id) has invalid shipID \(scenario.shipID) and game data has no ships; falling back to hardcoded ship 128")
            shipID = 128
        }
        let shipName = chosenShipName.flatMap { $0.isEmpty ? nil : $0 } ?? game.ship(shipID)?.name ?? ""

        let date: GameDate
        if scenario.startYear > 0 {
            date = GameDate(day: max(1, min(31, scenario.startDay)),
                            month: max(1, min(12, scenario.startMonth)),
                            year: scenario.startYear)
        } else {
            date = .defaultStart
        }

        var player = PlayerState(pilotName: name.isEmpty ? "Captain" : name,
                                 isMale: isMale,
                                 shipType: shipID,
                                 shipName: shipName,
                                 credits: max(0, scenario.cash),
                                 currentSystem: system,
                                 date: date)
        player.combatRating = scenario.kills
        player.nickname = nickname.isEmpty ? nil : nickname
        player.systemReputation = initialReputation(scenario: scenario, game: game)
        player.datePrefix = scenario.datePrefix
        player.dateSuffix = scenario.dateSuffix

        // Hull fittings become owned outfits, including `WeapType` weapons, or they can't be sold.
        if let hull = game.ship(shipID) {
            PilotEconomy.grantHullFittings(&player, ship: hull, game: game, seedBayFighters: false)
        }

        // `spöb.Flags2` 0x0040 starts destroyed; seeded once so a `U` op can undo it.
        let preDestroyed = game.spobs().filter(\.startsDestroyed).map(\.id)
        if !preDestroyed.isEmpty {
            player.destroyedStellars = Set(preDestroyed)
            Log.pilot.notice("PilotFactory.make: \(preDestroyed.count) stellar(s) start destroyed")
        }

        // Also marks the start system and neighbours explored and rolls first offers, as the original does.
        let engine = StoryEngine(game: game, player: player, seed: resolvedSeed)
        if !scenario.onStart.isEmpty {
            engine.apply(set: scenario.onStart,
                         source: "chär \(scenario.id) \"\(scenario.name)\" OnStart")
        }
        if let start = game.system(engine.player.currentSystem) {
            for link in start.links where link >= 128 && engine.isSystemVisible(link) {
                engine.player.exploredSystems.insert(link)
            }
        }
        engine.rerollMissionOffers()
        player = engine.player

        Log.pilot.debug("PilotFactory.make: pilot \"\(name, privacy: .public)\" started at system \(system) with ship \(shipID), credits=\(player.credits)")
        return player
    }

    public static func makeDefault(name: String, isMale: Bool, game: NovaGame,
                                   seed: UInt64? = nil) -> PlayerState {
        let scenario = game.selectableScenarios().first ?? game.startingChar()
        if let scenario {
            return make(name: name, isMale: isMale, scenario: scenario, game: game, seed: seed)
        }
        Log.pilot.error("PilotFactory.makeDefault: no chär scenario found in game data; falling back to bare Shuttle start")
        let shipID = game.ships().first?.id ?? 128
        return PlayerState(pilotName: name.isEmpty ? "Captain" : name, isMale: isMale,
                           shipType: shipID, shipName: game.ship(shipID)?.name ?? "",
                           credits: 0, currentSystem: game.startingSystem()?.id ?? 128)
    }

    private static func initialReputation(scenario: CharRes, game: NovaGame) -> [Int: Int] {
        SystemReputation.initial(statuses: scenario.govtStatuses.map { ($0.govt, $0.status) },
                                 govts: game.govtTable(), map: game.reputationMap())
    }
}
