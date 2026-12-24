import Foundation
import NovaSwiftKit
import NovaSwiftEngine

/// Escape pod respawn (0x0044d490, 0x0044d570, 0x004b3350). Host order: abort missions, `resetToClassZero`, move to `respawnStellar`, run `rand(30) + 15` days, `finishRespawn`.
public enum EscapePodRespawn {

    /// First shïp; the original ignores the scenario's ship.
    public static let classZeroShipID = 128

    public static func driftDays(roll30: Int) -> Int { roll30 + 15 }

    /// 0x00467710: depth-first from the death system over visible discovered neighbours; wants a travel-usable stellar with a shipyard (Flags 0x0008) and MinStatus met (-32767 always, 32767 never).
    /// The death system is never chosen. nil = host uses the first system.
    public static func respawnStellar(from deathSystem: Int, state: PlayerState, game: NovaGame,
                                      isVisible: (Int) -> Bool) -> (spob: Int, system: Int)? {
        var visited: Set<Int> = [deathSystem]
        func eligible(_ id: Int) -> Bool {
            !visited.contains(id) && state.isSystemExplored(id) && isVisible(id)
        }
        func scan(_ systemID: Int) -> Int? {
            guard let sys = game.system(systemID) else { return nil }
            for spobID in sys.spobs {
                guard let spob = game.spob(spobID),
                      spob.usableForTravel(destroyed: state.isStellarDestroyed(spobID)),
                      spob.hasShipyard, spob.minStatus != 32767 else { continue }
                let standing = state.reputation(atSystem: systemID)
                if spob.minStatus <= standing || spob.minStatus == -32767 { return spobID }
            }
            return nil
        }
        func recurse(_ systemID: Int) -> (Int, Int)? {
            visited.insert(systemID)
            let links = game.system(systemID)?.links ?? []
            for next in links where eligible(next) {
                if let found = scan(next) { return (found, next) }
            }
            for next in links where eligible(next) {
                if let found = recurse(next) { return found }
            }
            return nil
        }
        return recurse(deathSystem).map { (spob: $0.0, system: $0.1) }
    }

    /// Class 0 with stock fit and OnPurchase; keeps only `oütf` Flags 0x0004 outfits; cargo and junk are lost.
    public static func resetToClassZero(_ state: inout PlayerState, game: NovaGame) {
        state.outfits = state.outfits.filter { id, _ in (game.outfit(id)?.flags ?? 0) & 0x0004 != 0 }
        state.cargo = [:]
        state.shipType = classZeroShipID
        if let ship = game.ship(classZeroShipID) {
            PilotEconomy.grantHullFittings(&state, ship: ship, game: game)
            runControlBitSet(&state, ship.onPurchase, game: game,
                             source: "shïp \(ship.id) \"\(ship.name)\" OnPurchase")
        }
    }

    /// New registration (class name + four digits 1-9), standing reset to InitialRec. Armor refills to the max *shield* value (original bug, 0x0044d83f).
    public static func finishRespawn(_ state: inout PlayerState, game: NovaGame, galaxy: Galaxy,
                                     registrationDigits: [Int]) {
        let className = game.ship(state.shipType)?.displayName ?? ""
        state.shipName = className + " " + registrationDigits.prefix(4).map(String.init).joined()
        state.systemReputation = SystemReputation.initial(statuses: [], govts: game.govtTable(),
                                                          map: game.reputationMap())
        state.shield = nil
        state.fuel = nil
        state.armor = PilotEconomy.loadout(state, galaxy: galaxy)?.maxShield
    }

    /// Ejecting (0x00451024): old hull's OnRetire, non-persistent outfits lost, new stock fit owned.
    public static func eject(_ state: inout PlayerState, from oldShip: Int, into newShip: Int, game: NovaGame) {
        if let old = game.ship(oldShip) {
            runControlBitSet(&state, old.onRetire, game: game,
                             source: "shïp \(old.id) \"\(old.name)\" OnRetire")
        }
        state.outfits = state.outfits.filter { id, _ in (game.outfit(id)?.flags ?? 0) & 0x0004 != 0 }
        state.shipType = newShip
        if let ship = game.ship(newShip) {
            for (oid, count) in PilotEconomy.hullFittings(ship, game: game) { state.grantOutfit(oid, count: count) }
        }
    }

    private static func runControlBitSet(_ state: inout PlayerState, _ expr: String, game: NovaGame, source: String) {
        guard !expr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let engine = StoryEngine(game: game, player: state)
        engine.apply(set: expr, source: source)
        state = engine.player
    }
}
