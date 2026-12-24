import Foundation
import NovaSwiftKit
import NovaSwiftEngine

/// Hire Escort list, price and gate. Stock is the shipyard list in hire mode (0x00469e90): tech, daily HireRandom roll (redrawn on hire), Flags3 hides, DispWeight order.
/// Hiring costs a tenth of the scaled shipyard price plus a daily fee.
public enum EscortHire {

    public static func stock(game: NovaGame, spob: SpobRes, state: PlayerState) -> [ShipRes] {
        let day = state.date.julianDay
        return game.shipyardList(
            at: spob, hire: true,
            stocked: { PilotEconomy.escortAvailableToday(state, $0, day: day) },
            availabilityPasses: { NCBTest($0.availBits).evaluate(state) },
            requirePasses: { ($0.require & game.contributedBits(pilot: state)) == $0.require })
    }

    public static func price(_ ship: ShipRes, state: PlayerState, spob: SpobRes, galaxy: Galaxy) -> Int {
        PilotEconomy.escortHirePrice(ship, scale: SpaceportShops.rankPriceScale(state, at: spob, galaxy: galaxy),
                                     stellarTech: spob.techLevel)
    }

    /// Credits, Availability and wing room only; Require gates buying, not hiring (0x00498dc0).
    public static func canHire(_ ship: ShipRes, state: PlayerState, spob: SpobRes, galaxy: Galaxy) -> Bool {
        state.credits >= price(ship, state: state, spob: spob, galaxy: galaxy)
            && NCBTest(ship.availBits).evaluate(state)
            && PilotEconomy.canAddEscort(state)
    }

    @discardableResult
    public static func hire(_ state: inout PlayerState, _ ship: ShipRes, spob: SpobRes, galaxy: Galaxy) -> Bool {
        guard canHire(ship, state: state, spob: spob, galaxy: galaxy) else { return false }
        return PilotEconomy.hireEscort(&state, ship, day: state.date.julianDay,
                                       scale: SpaceportShops.rankPriceScale(state, at: spob, galaxy: galaxy),
                                       stellarTech: spob.techLevel)
    }

    public static func categoryLabel(_ category: Int) -> String {
        switch category {
        case 0: return "Fighter"
        case 1: return "Medium Ship"
        case 2: return "Warship"
        case 3: return "Freighter"
        default: return "Escort"
        }
    }

    /// `dësc` 14000-range, else class description (13000-range).
    public static func pilotDescription(_ ship: ShipRes, game: NovaGame) -> String {
        let pilot = game.descText(14000 + ship.id - 128)
        return pilot.isEmpty ? game.descText(13000 + ship.id - 128) : pilot
    }
}
