import Foundation

/// Governs what inter-player interactions actually *do* while players are
/// co-located. Every player always plays their own persistent galaxy/save — these
/// toggles never touch solo progression. They decide whether PvP damage/death is
/// real, whether PvP and trade are allowed, and whether outcomes inside an
/// authority's system carry back to a visitor's own galaxy.
///
/// See `docs/development/MULTIPLAYER.md`.
public struct SessionRules: Codable, Equatable, Sendable {
    public var pvpDamageReal: Bool
    public var deathReal: Bool
    public var friendlyFire: Bool
    public var allowPvP: Bool
    public var allowTrade: Bool
    public var carryEncounter: Bool
    /// Host's `GameSettings.gameSpeed.multiplier`, pushed to all guests; differing speeds make sims drift.
    public var gameSpeedMultiplier: Double

    public init(pvpDamageReal: Bool, deathReal: Bool, friendlyFire: Bool,
                allowPvP: Bool, allowTrade: Bool, carryEncounter: Bool,
                gameSpeedMultiplier: Double = 1.0) {
        self.pvpDamageReal = pvpDamageReal
        self.deathReal = deathReal
        self.friendlyFire = friendlyFire
        self.allowPvP = allowPvP
        self.allowTrade = allowTrade
        self.carryEncounter = carryEncounter
        self.gameSpeedMultiplier = gameSpeedMultiplier
    }

    public static let safe = SessionRules(
        pvpDamageReal: false, deathReal: false, friendlyFire: false,
        allowPvP: true, allowTrade: true, carryEncounter: false)

    public static let fullStakes = SessionRules(
        pvpDamageReal: true, deathReal: true, friendlyFire: true,
        allowPvP: true, allowTrade: true, carryEncounter: true)
}
