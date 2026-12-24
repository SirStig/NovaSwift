import Foundation
import NovaSwiftKit

public struct ContrabandResult: Equatable, Sendable {
    public let contrabandOutfits: [Int]
    public let contrabandCargo: [Int]
    public let smugglingMissions: [Int]
    public let fine: Int
    public let warningOnly: Bool
    public let smugglingPenalty: Int

    public var foundContraband: Bool {
        !contrabandOutfits.isEmpty || !contrabandCargo.isEmpty || !smugglingMissions.isEmpty
    }
}

public enum ContrabandScan {

    /// 0x00401800. nil if no ScanMask, SmugPenalty 0, or nothing illegal; no CrimeTol gate. Outfits are fined flat only, and junk with a ScanMask suppresses the outfit check.
    /// Mission cargo never costs standing (original quirk).
    public static func inspect(player: PlayerState, game: NovaGame, govtID: Int) -> ContrabandResult? {
        let govtMask = game.governmentScanMask(govtID)
        guard govtMask != 0, let govt = game.govt(govtID), govt.smugglePenalty != 0 else { return nil }

        let cargo = player.cargo.keys.filter { player.cargo[$0]! > 0 && game.isCargoContraband($0, to: govtID) }.sorted()
        let carriesScannableJunk = player.cargo.contains { $0.value > 0 && (game.junk($0.key)?.scanMask ?? 0) != 0 }
        let outfits = carriesScannableJunk ? [] :
            player.outfits.keys.filter { player.outfits[$0]! > 0 && game.isOutfitContraband($0, to: govtID) }.sorted()
        let smuggling = player.activeMissions.map(\.missionID)
            .filter { game.isMissionCargoContraband($0, to: govtID) }.sorted()

        guard !outfits.isEmpty || !cargo.isEmpty || !smuggling.isEmpty else { return nil }

        let scanFine = govt.scanFine
        var (amount, warningOnly) = Contraband.fine(scanFine: scanFine, cash: player.credits)
        if smuggling.isEmpty, cargo.isEmpty, scanFine < 0 { amount = 0 }   // outfits: flat fines only
        let smugPenalty = (outfits.isEmpty && cargo.isEmpty) ? 0 : max(0, govt.smugglePenalty)

        return ContrabandResult(contrabandOutfits: outfits, contrabandCargo: cargo,
                                smugglingMissions: smuggling, fine: amount,
                                warningOnly: warningOnly, smugglingPenalty: smugPenalty)
    }

    /// In flight pass `recordCrime: false` and flood via `Diplomacy.recordSmuggling`.
    @discardableResult
    public static func enforce(on player: inout PlayerState, game: NovaGame, govtID: Int,
                               recordCrime: Bool = true) -> ContrabandResult? {
        guard let result = inspect(player: player, game: game, govtID: govtID) else { return nil }
        if result.fine > 0 { player.credits = max(0, player.credits - result.fine) }
        if recordCrime, result.smugglingPenalty > 0 {
            player.recordCrime(.smuggling, against: govtID, game: game)
        }
        return result
    }
}
