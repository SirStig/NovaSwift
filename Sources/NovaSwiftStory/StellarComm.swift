import Foundation
import NovaSwiftKit
import NovaSwiftEngine

public struct StellarComm: Sendable {
    public let spobID: Int
    /// `MinStatus` 32767 or reputation below it (not -32767), unless AlwaysLand.
    public let denied: Bool
    public var bribable: Bool
    public var bribePrice: Int
    public let variant: Int
    /// Only the first press can win an undefended stellar.
    public var tributePressed = false

    /// nil for uninhabited (0x20) or gates. `bribeLatch` is the per-jump `Rand(100)`, -1 until rolled.
    public static func open(spob: SpobRes, system: Int, state: PlayerState, game: NovaGame,
                            diplomacy: Diplomacy?, bribeLatch: inout Int, rand: (Int) -> Int) -> StellarComm? {
        guard !spob.isUninhabited, !spob.isGate else { return nil }
        let variant = rand(5)
        let govt = spob.government >= 128 ? game.govt(spob.government) : nil
        let price = LandedServices.planetaryBribeCost(credits: state.credits, govtFlags: govt?.flags1 ?? 0, rand: rand)
        let rep = LandedServices.systemReputation(state, system: system, game: game)
        var denied = spob.minStatus == 32767 || (rep < spob.minStatus && spob.minStatus != -32767)
        if denied, spob.government >= 128 {
            if RankPrivilege.alwaysLands(at: spob.government, state: state, game: game) { denied = false }
        }
        if bribeLatch < 0 { bribeLatch = rand(100) }
        return StellarComm(spobID: spob.id, denied: denied,
                           bribable: LandedServices.stellarTakesBribes(govt: govt, latchRoll: bribeLatch),
                           bribePrice: price, variant: variant)
    }

    /// STR# 3002 entry `prompt × 5 + variant + 1`.
    func stellarLine(_ prompt: Int, _ game: NovaGame) -> String {
        game.stringList(3002)?.string(at: prompt * 5 + variant + 1) ?? ""
    }

    func shipLine(_ prompt: Int, _ game: NovaGame) -> String {
        game.stringList(3000)?.string(at: prompt * 5 + variant + 1) ?? ""
    }

    public func openingText(spob: SpobRes, state: PlayerState, game: NovaGame) -> String {
        if !denied || state.hasDominated(spob.id) { return stellarLine(0, game) + spob.name + "." }
        return shipLine(2, game)
    }

    public func status(spob: SpobRes, system: Int, state: PlayerState, game: NovaGame) -> (text: String, hostile: Bool)? {
        let list = game.stringList(2002)
        let label = list?.string(at: 196) ?? "Status:"
        if state.hasDominated(spob.id) {
            let word = spob.startsDominated ? (list?.string(at: 171) ?? "Owned") : (list?.string(at: 172) ?? "Dominated")
            return ("\(label) \(word)", false)
        }
        guard denied else { return nil }
        if LandedServices.systemReputation(state, system: system, game: game) < 0 {
            return ("\(label) \(list?.string(at: 174) ?? "Hostile")", true)
        }
        return ("\(label) \(list?.string(at: 173) ?? "Forbidden")", false)
    }

    /// `STR ` 7000 + graphic, else STR# 1100 entry graphic + 1.
    public static func classFragment(spob: SpobRes, game: NovaGame) -> String {
        guard let data = game.resources.resource(NovaType.spob, spob.id)?.data, data.count >= 6 else { return "" }
        let graphic = Int(Int16(bitPattern: UInt16(data[data.startIndex + 4]) << 8 | UInt16(data[data.startIndex + 5])))
        return game.singleString(graphic + 7000) ?? game.stringList(1100)?.string(at: graphic + 1) ?? ""
    }

    public enum GreetingsAction: Equatable, Sendable {
        case reply(String)
        case offerBribe(prompt: String, price: Int)
    }

    /// Greetings if landing is open, else Offer Bribe.
    public func greetings(spob: SpobRes, state: PlayerState, game: NovaGame) -> GreetingsAction {
        if !denied { return .reply(shipLine(9, game)) }
        if state.hasDominated(spob.id) { return .reply(stellarLine(4, game)) }
        guard bribable else { return .reply(stellarLine(9, game)) }
        return .offerBribe(prompt: stellarLine(8, game), price: bribePrice)
    }

    /// A refusal or failed haggle zeroes the latch (no bribes until next jump) and raises the price 1000.
    public enum BribeOutcome: Equatable, Sendable {
        case cannotAfford(String)
        case paid(price: Int, hudLine: String)
        case refused(String)
    }

    public mutating func settleBribe(paid: Bool, price: Int, spob: SpobRes, state: inout PlayerState,
                                     game: NovaGame, bribeLatch: inout Int) -> BribeOutcome {
        if state.credits < price { return .cannotAfford(stellarLine(4, game)) }
        bribable = false
        if paid {
            state.credits -= price
            let list = game.stringList(2002)
            let cleared = spob.isStation ? (list?.string(at: 95) ?? "you're cleared to dock.")
                                         : (list?.string(at: 98) ?? "you're cleared to land.")
            let tail = list?.string(at: 100) ?? "Commence final approach."
            return .paid(price: price, hudLine: "\(state.shipAddressName(game: game)), \(cleared) \(tail)")
        }
        bribeLatch = 0
        bribePrice += 1000
        return .refused(stellarLine(6, game))
    }

    public func tributeReply(_ outcome: TributeOutcome, spob: SpobRes, game: NovaGame) -> String {
        switch outcome {
        case .refused(.combatRatingTooLow):
            return stellarLine(1, game)
        case .dominated:
            return game.stringList(3002)?.string(at: spob.isStation ? 27 : 26) ?? ""
        case .defending, .stillDefending:
            return stellarLine(2, game)
        case .refused:
            return ""
        }
    }

    public static func releaseReply(spob: SpobRes, game: NovaGame) -> String {
        game.stringList(3002)?.string(at: spob.isStation ? 37 : 36) ?? ""
    }
}

/// 0x00482280, DLOG 1008. Haggle works on `Rand(100) ≤ 35`, rolled at open: once, to 75% rounded down to 100; any other haggle ends the deal.
public struct PaymentWindow: Sendable, Equatable {
    public private(set) var price: Int
    public private(set) var haggleWorks: Bool

    public enum Press: Equatable, Sendable { case pay, haggle }
    public enum Result: Equatable, Sendable { case open, paid, refused }

    public init(price: Int, rand: (Int) -> Int) {
        self.price = price
        haggleWorks = rand(100) <= 35
    }

    /// 0x004826a0: "me" with a ship targeted, else "us".
    public static func prompt(price: Int, game: NovaGame, hasShipTarget: Bool = false) -> String {
        let list = game.stringList(2002)
        let unit = price < 2 ? (list?.string(at: 32) ?? "credit") : (list?.string(at: 33) ?? "credits")
        let lead = hasShipTarget ? (list?.string(at: 187) ?? "Pay me") : (list?.string(at: 188) ?? "Pay us")
        return "\(lead) \(formatAmount(price)) \(unit)."
    }

    /// 0x00465af0: plain, `N,NNN`, then `N.NNM`.
    public static func formatAmount(_ n: Int) -> String {
        if n < 1000 { return "\(n)" }
        if n < 1_000_000 { return "\(n / 1000),\(String(format: "%03d", n % 1000))" }
        return "\(n / 1_000_000).\(String(format: "%02d", (n % 1_000_000) / 10_000))M"
    }

    public mutating func press(_ press: Press) -> Result {
        switch press {
        case .pay:
            return .paid
        case .haggle:
            guard haggleWorks else { return .refused }
            price = Int(Double(Int(Double(price) * 0.75)) * 0.01) * 100
            haggleWorks = false
            return .open
        }
    }
}
