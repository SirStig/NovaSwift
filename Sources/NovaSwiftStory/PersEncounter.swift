import Foundation
import NovaSwiftKit

public struct PersHailResult: Equatable, Sendable {
    public let personID: Int
    public let name: String
    /// `STR#` 7100.
    public let commQuote: String?
    /// `STR#` 7101.
    public let hailQuote: String?
    public let hailPictID: Int?
    public let offerMissionID: Int?
}

public enum PersEncounter {

    /// No grudge and non-negative system reputation.
    public static func likesPlayer(_ pers: PersRes, player: PlayerState) -> Bool {
        guard !player.persHoldsGrudge(pers.id) else { return false }
        guard pers.govt >= 0 else { return true }
        return player.reputationHere >= 0
    }

    /// AvailLoc 2.
    public static func offeredMission(_ pers: PersRes, player: PlayerState, game: NovaGame,
                                      engine: StoryEngine, boarding: Bool) -> Int? {
        guard pers.linkMission >= 128 else { return nil }
        if pers.offerMissionOnBoard != boarding { return nil }
        guard let m = game.mission(pers.linkMission),
              engine.isEligible(m, at: .persShip, spobID: nil) else { return nil }
        return m.id
    }

    /// Does not mutate; the caller marks quote-once via `markPersQuoteShown`.
    public static func hail(_ pers: PersRes, player: PlayerState, game: NovaGame,
                            engine: StoryEngine, boarding: Bool = false,
                            disabled: Bool = false, attacking: Bool = false) -> PersHailResult {
        let mission = offeredMission(pers, player: player, game: game, engine: engine, boarding: boarding)
        let missionAvailable = mission != nil
        let hasGrudge = player.persHoldsGrudge(pers.id)
        let likes = likesPlayer(pers, player: player)

        let spent = pers.quoteOnce && player.wasPersQuoteShown(pers.id)
        // Flag 0x0400.
        let missionGateOK = !pers.noQuoteWithoutMission || missionAvailable

        func str(_ listID: Int, _ index1: Int) -> String? {
            guard index1 >= 1, let list = game.stringList(listID), index1 <= list.strings.count else { return nil }
            let s = list.strings[index1 - 1]
            return s.isEmpty ? nil : s
        }

        var comm: String?
        if !boarding, !spent, missionGateOK, pers.commQuote >= 1 {
            comm = str(7100, pers.commQuote)
        }

        // Shown by default; each "only when" flag requires its condition.
        var hail: String?
        if !spent, missionGateOK, pers.hailQuote >= 1 {
            let conditional = pers.hailQuoteWhenGrudge || pers.hailQuoteWhenLikes
                || pers.hailQuoteWhenAttacking || pers.hailQuoteWhenDisabled
            let ok = !conditional
                || (pers.hailQuoteWhenGrudge && hasGrudge)
                || (pers.hailQuoteWhenLikes && likes)
                || (pers.hailQuoteWhenAttacking && attacking)
                || (pers.hailQuoteWhenDisabled && disabled)
            if ok { hail = str(7101, pers.hailQuote) }
        }

        return PersHailResult(personID: pers.id, name: pers.name,
                              commQuote: comm, hailQuote: hail,
                              hailPictID: pers.hailPict >= 128 ? pers.hailPict : nil,
                              offerMissionID: mission)
    }
}
