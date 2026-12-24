import Foundation
import NovaSwiftKit
import NovaSwiftEngine

/// The original's landed-service rules (ENGINE_RULES.md Batch 4): landing
/// clearance and fees, refuelling, the commodity price scale, shipyard pricing,
/// planetary bribes and the bar's racing bets. Pure functions over a
/// `PlayerState`, like `PilotEconomy`; the frontends own the windows.
public enum LandedServices {


    /// The per-system record (independent systems too). `game` is unused.
    public static func systemReputation(_ state: PlayerState, system: Int, game: NovaGame) -> Int {
        state.reputation(atSystem: system)
    }

    /// spöb +0x46.
    public static func isDominated(_ spob: SpobRes, _ state: PlayerState) -> Bool {
        state.hasDominated(spob.id)
    }

    // MARK: Trade center (EC-03)

    /// 0x0048c730: 1.25, 1.1 if governed with negative reputation, 1.5 if dominated (wins).
    public static func commodityScale(spob: SpobRes, state: PlayerState, game: NovaGame) -> Double {
        var scale = 1.25
        if spob.government >= 128, let system = game.owningSystem(ofSpob: spob.id, state: state),
           systemReputation(state, system: system, game: game) < 0 {
            scale = 1.1
        }
        if isDominated(spob, state) { scale = 1.5 }
        return scale
    }

    public struct TradeRow: Equatable, Sendable {
        public let cargoID: Int
        public let level: PriceLevel
        public let price: Int
        public let disaster: Bool
    }

    /// 0x0048c730: trunc(base/scale), base or trunc(base×scale), min 5; an active öops replaces it with base+delta. Junk rows take the highest-id match, no floor.
    /// Rank PriceMod never applies.
    public static func tradeRows(at spob: SpobRes, state: PlayerState, game: NovaGame) -> [TradeRow] {
        guard spob.hasCommodityExchange else { return [] }
        let scale = Float(commodityScale(spob: spob, state: state, game: game))
        var rows: [TradeRow] = []
        let disasters = activeDisasterDeltas(at: spob.id, state: state, game: game)
        for c in Commodity.allCases {
            let level = spob.priceLevel(c)
            guard level.isTraded else { continue }
            let base = game.commodityBasePrice(c)
            if let delta = disasters[c] {
                rows.append(TradeRow(cargoID: c.cargoID, level: level, price: max(5, base + delta), disaster: true))
                continue
            }
            let p = Commodity.prices(base: base, scale: scale)
            let price: Int
            switch level {
            case .low: price = p.low
            case .high: price = p.high
            default: price = p.medium
            }
            rows.append(TradeRow(cargoID: c.cargoID, level: level, price: price, disaster: false))
        }
        var boughtHere: JunkRes?, soldHere: JunkRes?
        for j in game.junks().sorted(by: { $0.id < $1.id }) {
            if j.highs.contains(spob.id), NCBTest(j.buyOn).evaluate(state) { boughtHere = j }
            if j.lows.contains(spob.id), NCBTest(j.sellOn).evaluate(state) { soldHere = j }
        }
        if let j = boughtHere {
            rows.append(TradeRow(cargoID: j.id, level: .high,
                                 price: Int((Float(j.basePrice) * scale).rounded(.towardZero)), disaster: false))
        }
        if let j = soldHere {
            rows.append(TradeRow(cargoID: j.id, level: .low,
                                 price: Int((Float(j.basePrice) / scale).rounded(.towardZero)), disaster: false))
        }
        return rows
    }

    static func activeDisasterDeltas(at spobID: Int, state: PlayerState, game: NovaGame) -> [Commodity: Int] {
        var out: [Commodity: Int] = [:]
        for id in (state.activeDisasters ?? [:]).keys.sorted() {
            guard let o = game.oops(id), let c = o.commodityEnum,
                  disasterStellar(o, state: state) == spobID else { continue }
            out[c] = o.priceDelta
        }
        return out
    }

    public static func activeDisasterNames(at spobID: Int, state: PlayerState, game: NovaGame) -> [String] {
        (state.activeDisasters ?? [:]).keys.sorted().compactMap { game.oops($0) }
            .filter { disasterStellar($0, state: state) == spobID }
            .map(\.name)
    }

    /// 0x0048d6f0, DITL item 12; STR# 2002 #363-#368. Junk on `junkRows` is left out.
    public static func tradeStatus(state: PlayerState, game: NovaGame, shipCapacity own: Int,
                                   fleetCapacity fleet: Int, junkRows: Set<Int>) -> String {
        let text = OriginalText(game: game)
        func tons(_ n: Int) -> String { text.misc(n == 1 ? 1 : 2) }
        var missions = 0, missionTons = 0
        for am in state.activeMissions where am.isCarryingCargo {
            let type = am.resolvedCargoType ?? game.mission(am.missionID)?.cargoType ?? -1
            let qty = am.resolvedCargoQty ?? game.mission(am.missionID).map { abs($0.cargoQty) } ?? 0
            guard type != -1, qty >= 0 else { continue }
            missions += 1
            missionTons += qty
        }
        var junks = 0, junkTons = 0
        for (id, n) in state.cargo where id >= 128 && n > 0 && !junkRows.contains(id) {
            junks += 1
            junkTons += n
        }
        var s = ""
        if missions + junks > 0 {
            s += text.misc(0x16b) + " "
            let total = missionTons + junkTons
            if total > 0 { s += "\(total) \(tons(total)) " + text.misc(0x187) + " " }
            if missions > 0 {
                s += text.misc(0x16f)
                if junks > 0 { s += " " + text.misc(0x188) + " " }
            }
            if junks > 0 { s += text.misc(0x170) }
            s += "\r\r"
        }
        let used = state.usedCargoSpace
        s += text.misc(0x16c)
        if own < fleet { s += " " + text.misc(0x16d) }
        s += ": "
        var ownUsed = used
        if own < fleet { ownUsed = max(0, used - missionTons - (fleet - own)) + missionTons }
        let ownFree = max(0, own - ownUsed)
        s += "\(ownFree) \(tons(ownFree))"
        if own < fleet {
            let escortFree = max(0, fleet - used)
            s += "\r" + text.misc(0x16c) + " " + text.misc(0x16e) + ": \(escortFree) \(tons(escortFree))"
        }
        return s
    }

    public static func tradeDisasterLine(at spobID: Int, state: PlayerState, game: NovaGame) -> String? {
        let text = OriginalText(game: game)
        guard let o = (state.activeDisasters ?? [:]).keys.sorted().compactMap({ game.oops($0) })
            .first(where: { disasterStellar($0, state: state) == spobID }) else { return nil }
        let commodity = Commodity(rawValue: o.commodity).map { game.commodityName($0) } ?? ""
        return o.name + " " + text.misc(0xc0) + " " + text.misc(o.priceDelta < 1 ? 0xc2 : 0xc1)
            + " " + text.misc(0xb5) + " " + commodity + "."
    }

    public static func disasterRaised(cargoID: Int, at spobID: Int, state: PlayerState, game: NovaGame) -> Bool? {
        for (c, delta) in activeDisasterDeltas(at: spobID, state: state, game: game) where c.cargoID == cargoID {
            return delta > 0
        }
        return nil
    }

    public static func disasterStellar(_ o: OopsRes, state: PlayerState) -> Int? {
        if o.stellar >= 128 { return o.stellar }
        if o.stellar == -1 { return state.disasterStellars?[o.id] }
        return nil
    }

    /// 0x0048c730: a click moves at most 10, the prompt caps at 32000.
    public static func tradeQuantity(buying: Bool, prompted: Int?, credits: Int, price: Int,
                                     cargoFree: Int, held: Int) -> Int {
        if buying {
            guard price > 0, cargoFree > 0 else { return 0 }
            let affordable = credits / price
            if let prompted { return max(0, min(prompted, affordable, cargoFree, 32000)) }
            return max(0, min(10, affordable, cargoFree))
        }
        let limit = min(held, 32000)
        if let prompted { return max(0, min(prompted, limit)) }
        return max(0, min(10, limit))
    }

    // MARK: Landing (EC-04, EC-05)

    public enum LandingClearance: Equatable, Sendable {
        case granted
        case denied
        case cannotPayFee(Int)
    }

    /// 0x00457580, also used for gates: an unaffordable fee refuses; else MinStatus (-32767 always, 32767 never), domination, bribe timer or uninhabited non-gate clears.
    /// A failed govt Require overrides those; mission stellar or AlwaysLand rank clears again.
    public static func landingClearance(spob: SpobRes, system: Int, state: PlayerState, game: NovaGame,
                                        diplomacy: Diplomacy?, contributedBits: UInt64,
                                        bribed: Bool = false) -> LandingClearance {
        if spob.landingFee > 0, !isDominated(spob, state), state.credits < spob.landingFee {
            return .cannotPayFee(spob.landingFee)
        }
        let minStatus = spob.minStatus
        let rep = systemReputation(state, system: system, game: game)
        var cleared = (rep >= minStatus || minStatus == -32767) && minStatus != 32767
        if isDominated(spob, state) || bribed || (spob.isUninhabited && !spob.isGate) { cleared = true }
        if spob.government >= 128, let govt = game.govt(spob.government),
           govt.require != 0, contributedBits & govt.require != govt.require {
            cleared = false
        }
        if !cleared {
            cleared = state.activeMissions.contains {
                $0.travelSpobID == spob.id || $0.returnSpobID == spob.id
            }
        }
        if !cleared { cleared = RankPrivilege.alwaysLands(at: spob.government, state: state, game: game) }
        return cleared ? .granted : .denied
    }

    /// The fee is taken even if the gate then fails. Balance clamps at 0.
    @discardableResult
    public static func chargeGateFee(spob: SpobRes, state: inout PlayerState) -> Int {
        let fee = landingFee(spob: spob, state: state)
        guard fee > 0 else { return 0 }
        state.credits = max(0, state.credits - fee)
        return fee
    }

    /// Free at a dominated stellar (0x00457580).
    public static func landingFee(spob: SpobRes, state: PlayerState) -> Int {
        guard spob.landingFee > 0, !isDominated(spob, state) else { return 0 }
        return spob.landingFee
    }

    public static func refusalMessage(_ clearance: LandingClearance, spob: SpobRes, game: NovaGame) -> String? {
        let list = game.stringList(2002)
        func s(_ i: Int, _ fallback: String) -> String { list?.string(at: i) ?? fallback }
        switch clearance {
        case .granted:
            return nil
        case .denied:
            if spob.isHypergate { return s(81, "Hypergate usage denied.") }
            return spob.isStation ? s(82, "Docking request denied.") : s(83, "Landing request denied.")
        case .cannotPayFee:
            let currency = s(33, "credits")
            let tail: String
            if spob.isHypergate { tail = s(62, "to pay the hypergate fee.") }
            else if spob.isStation { tail = s(63, "to pay the docking fee.") }
            else { tail = s(64, "to pay the landing fee.") }
            return "\(s(61, "You don't have enough")) \(currency) \(tail)"
        }
    }

    // MARK: Refuel (EC-23)

    /// 0x00491f30: whole units only, free if dominated, else 1 cr a unit while credits last. Nothing if uninhabited.
    public static func refuel(fuel: Double, capacity: Int, credits: Int,
                              dominated: Bool, uninhabited: Bool) -> (fuel: Double, cost: Int)? {
        guard !uninhabited else { return nil }
        let whole = Double(Int(fuel))
        var need = max(0, Int(Double(capacity) - whole))
        if !dominated { need = min(need, max(0, credits)) }
        return (whole + Double(need), dominated ? 0 : need)
    }

    // MARK: Shipyard pricing (EC-09, EC-10)

    /// 0x00491f30: product of PriceMod×0.01 over allied ranks, single precision. PriceMod < 1 loads as 100.
    public static func rankPriceScale(_ state: PlayerState, stellarGovt govt: Int, game: NovaGame,
                                      diplomacy: Diplomacy?) -> Float {
        guard govt >= 128 else { return 1 }
        var scale: Float = 1
        for rid in state.activeRanks.sorted() {
            guard let r = game.rank(rid), r.govt >= 128 else { continue }
            guard r.govt == govt || (diplomacy?.areAllied(govt, r.govt) ?? false) else { continue }
            let mod = r.priceModifier < 1 ? 100 : r.priceModifier
            scale = Float(Double(mod) * 0.01 * Double(scale))
        }
        return scale
    }

    /// 0x0049d640: 3% per tech level (both below 6, item lower, base > 99), rank scale, then truncate over 100 to 10, 100 or 1000; min 1.
    /// Double products on a single-precision scale (14,000 × 0.9 gives 12,500).
    public static func scaledPurchasePrice(_ base: Int, scale: Float, itemTech: Int, stellarTech: Int) -> Int {
        guard base > 0 else { return 0 }
        var price = base
        if itemTech < 6, stellarTech < 6, itemTech < stellarTech, base > 99 {
            price = Int(Double(base) * Double(100 - 3 * (stellarTech - itemTech)) * 0.01)
        }
        price = Int(Double(price) * Double(scale))
        if price > 100_000 { price = price / 1000 * 1000 }
        else if price > 10_000 { price = price / 100 * 100 }
        else if price > 100 { price = price / 10 * 10 }
        return max(1, price)
    }

    /// 0x00469100: quarter hull cost plus half of non-persistent outfits (Flags 0x0004 stay), truncating each step.
    public static func rawTradeInValue(_ state: PlayerState, game: NovaGame) -> Int {
        guard let hull = game.ship(state.shipType) else { return 0 }
        var total = Int(Double(hull.cost) * 0.25)
        for (id, count) in state.ownedOutfits.sorted(by: { $0.key < $1.key }) where count > 0 {
            guard let o = game.outfit(id), o.flags & 0x0004 == 0 else { continue }
            total = Int(Double(total) + Double(count * o.effectiveCost(shipMass: hull.mass)) * 0.5)
        }
        return max(0, total)
    }

    /// `scaledPurchasePrice` applied twice (0x00492f30).
    public static func tradeInValue(_ state: PlayerState, game: NovaGame, scale: Float, stellarTech: Int) -> Int {
        let tech = game.ship(state.shipType)?.techLevel ?? 0
        let once = scaledPurchasePrice(rawTradeInValue(state, game: game), scale: scale,
                                       itemTech: tech, stellarTech: stellarTech)
        return scaledPurchasePrice(once, scale: scale, itemTech: tech, stellarTech: stellarTech)
    }

    public static func shipPrice(_ ship: ShipRes, scale: Float, stellarTech: Int) -> Int {
        scaledPurchasePrice(ship.cost, scale: scale, itemTech: ship.techLevel, stellarTech: stellarTech)
    }

    public static func hirePrice(_ ship: ShipRes, scale: Float, stellarTech: Int) -> Int {
        Int(Double(shipPrice(ship, scale: scale, stellarTech: stellarTech)) * 0.1)
    }

    // MARK: Planetary bribe (EC-25)

    /// 0x00480030: Rand(max(1, trunc(credits×1e-6)))×1000+3000, ×1.5 for Flags 0x8000, cap trunc(credits×0.333), floor to 1000, clamp [1000, 900000].
    public static func planetaryBribeCost(credits: Int, govtFlags: UInt16, rand: (Int) -> Int) -> Int {
        let n = max(1, Int(Double(credits) * 1e-6))
        var cost = rand(n) * 1000 + 3000
        if govtFlags & 0x8000 != 0 { cost = Int(Double(cost) * 1.5) }
        cost = min(cost, Int(Double(credits) * 0.333))
        cost = cost / 1000 * 1000
        return min(900_000, max(1000, cost))
    }

    /// Flags 0x8000 always; else latch roll > 30 and ungoverned or Flags 0x4000.
    public static func stellarTakesBribes(govt: GovtRes?, latchRoll: Int) -> Bool {
        if let govt, govt.flags1 & 0x8000 != 0 { return true }
        guard latchRoll > 30 else { return false }
        guard let govt else { return true }
        return govt.flags1 & 0x4000 != 0
    }

    // MARK: Bar gambling (EC-26)

    /// `FUN_0047dc50`: wager min(credits, 1000), or typed up to 10000. A repeat winner rerolls to lose. Wins pay 4×.
    public struct RaceBet: Sendable, Equatable {
        public var lastWinner = -1

        public init() {}

        public static func standardWager(credits: Int) -> Int { min(max(0, credits), 1000) }
        public static func maxPromptedWager(credits: Int) -> Int { min(max(0, credits), 10000) }

        public mutating func race(pick: Int, wager: Int, rand: (Int) -> Int) -> (winner: Int, payout: Int) {
            var winner = rand(4)
            if winner == lastWinner {
                repeat { winner = rand(4) } while winner == lastWinner || winner == pick
            }
            lastWinner = winner
            return (winner, winner == pick ? wager * 4 : 0)
        }
    }
}
