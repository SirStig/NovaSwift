import Foundation
import NovaSwiftKit

/// Bar racing (0x0047dc50). The last winner isn't saved.
public enum RaceColor: Int, CaseIterable, Sendable {
    case blue = 1, green = 2, yellow = 3, red = 4

    public var index: Int { rawValue - 1 }
    public init?(index: Int) { self.init(rawValue: index + 1) }

    public var name: String {
        switch self {
        case .blue: return "Blue"
        case .green: return "Green"
        case .yellow: return "Yellow"
        case .red: return "Red"
        }
    }

    /// 8530+ idle, 8540+ chosen, 8550+ wins, 8560+ disabled.
    public var idlePictID: Int { 8530 + index }
    public var chosenPictID: Int { 8540 + index }
    public var winPictID: Int { 8550 + index }
    public var losePictID: Int { 8560 + index }

    public static let chooserPictID = 8529
    public var clipName: String { "Race \(rawValue).mov" }
}

public struct RaceSession: Sendable, Equatable {
    public var bet = LandedServices.RaceBet()

    public init() {}

    public struct Outcome: Sendable, Equatable {
        public var pick: RaceColor
        public var winner: RaceColor
        public var stake: Int
        public var payout: Int
        public var won: Bool { payout > 0 }
        public var net: Int { payout - stake }
    }

    public static func canBet(amount: Int, credits: Int) -> Bool { amount > 0 && credits >= amount }

    /// Charges and pays in one step; nil if not allowed.
    @discardableResult
    public mutating func place(pick: RaceColor, amount: Int, credits: inout Int,
                               rand: (Int) -> Int) -> Outcome? {
        guard Self.canBet(amount: amount, credits: credits) else { return nil }
        credits -= amount
        let race = bet.race(pick: pick.index, wager: amount, rand: rand)
        credits += race.payout
        return Outcome(pick: pick, winner: RaceColor(index: race.winner) ?? .blue, stake: amount, payout: race.payout)
    }
}
