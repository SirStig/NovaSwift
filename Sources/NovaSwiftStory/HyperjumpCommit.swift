import Foundation
import NovaSwiftKit
import NovaSwiftEngine

/// Arrival bookkeeping for frontends without the Apple mission services (Godot): fuel, explored, nebula events, offer reroll, date.
public enum HyperjumpCommit {
    /// `extraDays` is the most any attached escort's hull costs. Returns days elapsed.
    @discardableResult
    public static func apply(_ state: inout PlayerState, game: NovaGame, galaxy: Galaxy,
                             destination: Int, passedThrough: [Int] = [],
                             shipFuel: Double?, extraDays: Int = 0,
                             services: GameServices? = nil) -> Int {
        state.fuel = shipFuel
        let days = max(PilotEconomy.travelDays(state, galaxy: galaxy), extraDays)
        let engine = StoryEngine(game: game, player: state, services: services)
        engine.playerJumped(toSystem: destination, via: passedThrough)
        engine.advanceDays(days)
        state = engine.player
        return days
    }
}
