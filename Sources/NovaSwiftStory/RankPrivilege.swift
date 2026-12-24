import Foundation
import NovaSwiftKit

/// 0x0046e860: `ränk.Flags` 0x0100 won't attack, 0x0200 always land.
/// Applies to every government allied with the rank's (0x0046bc90; never derelict govts).
public enum RankPrivilege {
    public static let wontAttack = 0x0100
    public static let alwaysLand = 0x0200

    static func govtTable(_ game: NovaGame) -> [Int: GovtRes] {
        game.memo("RankPrivilege.govtTable") {
            Dictionary(game.govts().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        }
    }

    public static func has(_ flag: Int, govt: Int, activeRanks: Set<Int>, game: NovaGame) -> Bool {
        guard govt >= 128, !activeRanks.isEmpty else { return false }
        let table = govtTable(game)
        for rid in activeRanks.sorted() {
            guard let r = game.rank(rid), r.flags & flag != 0, r.govt >= 128 else { continue }
            if GovtRelations.allied(r.govt, govt, govts: table) { return true }
        }
        return false
    }

    public static func governments(with flag: Int, activeRanks: Set<Int>, game: NovaGame) -> Set<Int> {
        guard !activeRanks.isEmpty else { return [] }
        let table = govtTable(game)
        var out = Set<Int>()
        for rid in activeRanks.sorted() {
            guard let r = game.rank(rid), r.flags & flag != 0, r.govt >= 128 else { continue }
            for g in table.keys where GovtRelations.allied(r.govt, g, govts: table) { out.insert(g) }
        }
        return out
    }

    public static func alwaysLands(at govt: Int, state: PlayerState, game: NovaGame) -> Bool {
        has(alwaysLand, govt: govt, activeRanks: state.activeRanks, game: game)
    }
}
