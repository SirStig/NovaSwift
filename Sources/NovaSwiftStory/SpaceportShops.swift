import Foundation
import NovaSwiftKit
import NovaSwiftEngine

/// Outfitter and shipyard listing rules shared by both frontends.
public enum SpaceportShops {


    /// 0x0046a220. Flags 0x4000 / 0x0100 hiding applies only to unowned; owned sell-back items (spöb Flags2 0x0400, oütf 0x0800) are merged in.
    public static func outfitList(game: NovaGame, spob: SpobRes, state: PlayerState,
                                  diplomacy: Diplomacy, owned: [Int: Int]) -> [OutfRes] {
        game.outfitList(at: spob, day: state.date.julianDay, owned: owned,
                        availabilityPasses: { game.outfitAvailabilityPasses($0, pilot: state) },
                        requirePasses: { game.outfitRequirePasses($0, pilot: state, at: spob,
                                                                  diplomacy: diplomacy) })
    }

    public static func outfitSellOnlyIDs(game: NovaGame, spob: SpobRes, state: PlayerState,
                                         diplomacy: Diplomacy) -> Set<Int> {
        let forSale = Set(outfitList(game: game, spob: spob, state: state, diplomacy: diplomacy, owned: [:]).map(\.id))
        let listed = Set(outfitList(game: game, spob: spob, state: state, diplomacy: diplomacy,
                                    owned: state.outfits).map(\.id))
        return listed.subtracting(forSale)
    }

    public static func canBuyOutfit(_ o: OutfRes, game: NovaGame, galaxy: Galaxy, spob: SpobRes,
                                    state: PlayerState, diplomacy: Diplomacy, sellOnly: Set<Int>) -> Bool {
        !sellOnly.contains(o.id)
            && PilotEconomy.canBuyOutfit(state, o, galaxy: galaxy)
            && game.lockState(for: o, pilot: state, at: spob, diplomacy: diplomacy) == .available
    }


    /// Bible `shïp.Flags3` 0x0100/0x0200 hide hulls outright when Availability/Require isn't met, unless already flown.
    public static func shipyardList(game: NovaGame, spob: SpobRes, state: PlayerState) -> [ShipRes] {
        let day = state.date.julianDay
        guard spob.hasShipyard else { return [] }
        return game.shipyardList(
            at: spob, hire: false,
            stocked: { s in
                NovaGame.stocked(buyRandom: s.buyRandom,
                                 roll: NovaGame.dailyStockRoll(day: day, itemID: s.id, salt: 1,
                                                               redraw: state.stockRerollCount(shipType: s.id, hire: false, day: day)))
            },
            availabilityPasses: { NCBTest($0.availBits).evaluate(state) },
            requirePasses: { ($0.require & game.contributedBits(pilot: state)) == $0.require })
    }

    public static func rankPriceScale(_ state: PlayerState, at spob: SpobRes, galaxy: Galaxy) -> Float {
        LandedServices.rankPriceScale(state, stellarGovt: spob.government, game: galaxy.game,
                                      diplomacy: galaxy.makeDiplomacy())
    }

    public static func tradeInValue(_ state: PlayerState, at spob: SpobRes, galaxy: Galaxy) -> Int {
        PilotEconomy.tradeInValue(state, game: galaxy.game,
                                  scale: rankPriceScale(state, at: spob, galaxy: galaxy), stellarTech: spob.techLevel)
    }

    /// After tech markdown, rank scale and rounding, less trade-in.
    public static func netPrice(_ state: PlayerState, of ship: ShipRes, at spob: SpobRes, galaxy: Galaxy) -> Int {
        PilotEconomy.netPrice(state, of: ship, game: galaxy.game,
                              scale: rankPriceScale(state, at: spob, galaxy: galaxy), stellarTech: spob.techLevel)
    }

    @discardableResult
    public static func buyShip(_ state: inout PlayerState, _ ship: ShipRes, at spob: SpobRes, galaxy: Galaxy,
                                shipName: String? = nil, rolled: Bool = false) -> Bool {
        PilotEconomy.buyShip(&state, ship, game: galaxy.game,
                             scale: rankPriceScale(state, at: spob, galaxy: galaxy), stellarTech: spob.techLevel,
                             shipName: shipName, rolled: rolled)
    }

    public static func canBuyShip(_ ship: ShipRes, game: NovaGame, galaxy: Galaxy, spob: SpobRes,
                                  state: PlayerState) -> Bool {
        ship.id != state.shipType
            && state.credits >= netPrice(state, of: ship, at: spob, galaxy: galaxy)
            && game.lockState(for: ship, pilot: state) == .available
    }

    public static func classDescription(_ ship: ShipRes, game: NovaGame) -> String {
        game.descText(13000 + ship.id - 128)
    }

    public static func standardWeapons(_ ship: ShipRes, game: NovaGame) -> [String] {
        aggregate(ship.weapons.map { (id: $0.id, count: $0.count) }) { game.weapon($0)?.name.novaDisplayName }
    }

    public static func standardOutfits(_ ship: ShipRes, game: NovaGame) -> [String] {
        aggregate(ship.outfits.map { (id: $0.id, count: $0.count) }) { game.outfit($0)?.displayName }
    }

    private static func aggregate(_ items: [(id: Int, count: Int)], name: (Int) -> String?) -> [String] {
        var counts: [Int: Int] = [:]
        for item in items where item.count > 0 { counts[item.id, default: 0] += item.count }
        return counts.sorted { $0.key < $1.key }.map { id, n in
            let label = name(id) ?? "#\(id)"
            return n > 1 ? "\(n) × \(label)" : label
        }
    }

    // MARK: Refuel (EC-23)

    public static func maxFuel(_ state: PlayerState, galaxy: Galaxy) -> Double? {
        PilotEconomy.loadout(state, galaxy: galaxy)?.maxFuel
    }

    public static func currentFuel(_ state: PlayerState, galaxy: Galaxy) -> Double {
        state.fuel ?? (maxFuel(state, galaxy: galaxy) ?? 0)
    }

    public static func needsRecharge(_ state: PlayerState, spob: SpobRes, galaxy: Galaxy) -> Bool {
        guard !spob.isUninhabited, let maxFuel = maxFuel(state, galaxy: galaxy) else { return false }
        return currentFuel(state, galaxy: galaxy) < maxFuel - 0.5
    }

    /// 0x00491f30 item 4: 1 credit a unit, free at a dominated stellar.
    @discardableResult
    public static func recharge(_ state: inout PlayerState, spob: SpobRes, galaxy: Galaxy) -> Int? {
        guard let maxFuel = maxFuel(state, galaxy: galaxy),
              let fill = LandedServices.refuel(fuel: currentFuel(state, galaxy: galaxy), capacity: Int(maxFuel),
                                               credits: state.credits, dominated: state.hasDominated(spob.id),
                                               uninhabited: spob.isUninhabited) else { return nil }
        state.credits -= fill.cost
        state.fuel = fill.fuel
        return fill.cost
    }

    /// ModType 19 (0x004250f0), on docking: no dominated waiver, inhabited only.
    @discardableResult
    public static func autoRecharge(_ state: inout PlayerState, spob: SpobRes, galaxy: Galaxy) -> Int? {
        guard !spob.isUninhabited,
              PilotEconomy.loadout(state, galaxy: galaxy)?.hasAutoRefuel == true,
              let maxFuel = maxFuel(state, galaxy: galaxy) else { return nil }
        let current = currentFuel(state, galaxy: galaxy)
        guard let fill = LandedServices.refuel(fuel: current, capacity: Int(maxFuel), credits: state.credits,
                                               dominated: false, uninhabited: false),
              fill.fuel > current else { return nil }
        state.credits -= fill.cost
        state.fuel = fill.fuel
        return fill.cost
    }
}
