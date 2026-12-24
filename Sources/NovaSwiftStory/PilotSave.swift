import Foundation
import NovaSwiftKit

/// Native `.evpilot` (JSON) save, not the original `.plt`. Missing keys decode to defaults.
public struct PilotSave: Codable, Sendable, Identifiable {
    public static let currentFormatVersion = 1
    public static let fileExtension = "evpilot"

    public var formatVersion: Int
    public var id: UUID
    public var pilotGroupID: UUID
    public var displayName: String
    public var scenarioName: String
    public var createdAt: Date
    public var updatedAt: Date
    public var playtimeSeconds: Double
    public var dataFingerprint: String

    public var snapshot: Snapshot

    public var player: PlayerState

    public struct Snapshot: Codable, Sendable {
        public var shipName: String
        public var systemName: String
        public var credits: Int
        public var combatRating: Int
        public var ratingTitle: String

        public init(shipName: String = "", systemName: String = "", credits: Int = 0,
                    combatRating: Int = 0, ratingTitle: String = "") {
            self.shipName = shipName
            self.systemName = systemName
            self.credits = credits
            self.combatRating = combatRating
            self.ratingTitle = ratingTitle
        }
    }


    public init(id: UUID = UUID(),
                pilotGroupID: UUID? = nil,
                displayName: String,
                scenarioName: String,
                player: PlayerState,
                snapshot: Snapshot,
                dataFingerprint: String = "",
                createdAt: Date = Date(),
                updatedAt: Date = Date(),
                playtimeSeconds: Double = 0,
                formatVersion: Int = PilotSave.currentFormatVersion) {
        self.formatVersion = formatVersion
        self.id = id
        self.pilotGroupID = pilotGroupID ?? id
        self.displayName = displayName
        self.scenarioName = scenarioName
        self.player = player
        self.snapshot = snapshot
        self.dataFingerprint = dataFingerprint
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.playtimeSeconds = playtimeSeconds
    }

    public init(id: UUID = UUID(),
                pilotGroupID: UUID? = nil,
                displayName: String,
                scenarioName: String,
                player: PlayerState,
                game: NovaGame?,
                dataFingerprint: String = "",
                createdAt: Date = Date(),
                updatedAt: Date = Date(),
                playtimeSeconds: Double = 0) {
        self.init(id: id, pilotGroupID: pilotGroupID, displayName: displayName, scenarioName: scenarioName,
                  player: player, snapshot: PilotSave.snapshot(for: player, game: game),
                  dataFingerprint: dataFingerprint, createdAt: createdAt,
                  updatedAt: updatedAt, playtimeSeconds: playtimeSeconds)
    }

    public mutating func refreshSnapshot(game: NovaGame?) {
        snapshot = PilotSave.snapshot(for: player, game: game)
    }

    public static func snapshot(for player: PlayerState, game: NovaGame?) -> Snapshot {
        let shipName = !player.shipName.isEmpty ? player.shipName
            : (game?.ship(player.shipType)?.name ?? "")
        let systemName = game?.system(player.currentSystem)?.displayName ?? ""
        return Snapshot(shipName: shipName, systemName: systemName,
                        credits: player.credits, combatRating: player.combatRating,
                        ratingTitle: CombatRating.title(forRating: player.combatRating))
    }


    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        formatVersion   = (try? c.decodeIfPresent(Int.self, forKey: .formatVersion)) ?? nil ?? 1
        id              = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? nil ?? UUID()
        pilotGroupID    = (try? c.decodeIfPresent(UUID.self, forKey: .pilotGroupID)) ?? nil ?? id
        displayName     = (try? c.decodeIfPresent(String.self, forKey: .displayName)) ?? nil ?? "Captain"
        scenarioName    = (try? c.decodeIfPresent(String.self, forKey: .scenarioName)) ?? nil ?? ""
        createdAt       = (try? c.decodeIfPresent(Date.self, forKey: .createdAt)) ?? nil ?? Date()
        updatedAt       = (try? c.decodeIfPresent(Date.self, forKey: .updatedAt)) ?? nil ?? Date()
        playtimeSeconds = (try? c.decodeIfPresent(Double.self, forKey: .playtimeSeconds)) ?? nil ?? 0
        dataFingerprint = (try? c.decodeIfPresent(String.self, forKey: .dataFingerprint)) ?? nil ?? ""
        snapshot        = (try? c.decodeIfPresent(Snapshot.self, forKey: .snapshot)) ?? nil ?? Snapshot()
        player          = try c.decode(PlayerState.self, forKey: .player)
    }
}

/// EV Nova's combat-rating titles (Bible Appendix I), keyed off the pilot's
/// combat rating (sum of destroyed ships' `shïp.Strength`). All 11 documented
/// tiers, verbatim thresholds.
public enum CombatRating {
    public static let titles = [
        "No Ability", "Little Ability", "Fair Ability", "Average Ability",
        "Good Ability", "Competent", "Very Competent", "Worthy of Note",
        "Dangerous", "Deadly", "Frightening",
    ]
    private static let thresholds = [0, 1, 100, 200, 400, 800, 1600, 3200, 6400, 12800, 25600]

    public static func title(forRating rating: Int) -> String {
        titles[tierIndex(forRating: rating)]
    }

    /// STR# 138 entry `tier + 1`.
    public static func tierIndex(forRating rating: Int) -> Int {
        var index = 0
        for (i, t) in thresholds.enumerated() where rating >= t { index = i }
        return index
    }
}
