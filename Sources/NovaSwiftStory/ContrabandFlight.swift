import Foundation
import NovaSwiftKit

extension PlayerState {
    /// Scanners and hails address the player by ship name (`DAT_00599acc`), not pilot name.
    /// No ship name falls back to the hull name (0x00489d70), then the pilot name.
    public func shipAddressName(game: NovaGame?) -> String {
        let named = shipName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !named.isEmpty { return named }
        if let hull = game?.ship(shipType)?.name, !hull.isEmpty { return hull }
        return pilotName
    }
}

public struct PlayerScanOutcome: Equatable, Sendable {
    /// `mïsn` Flags 0x0020.
    public var failedMissionIDs: [Int] = []
    public var result: ContrabandResult?
    public var scannerGovt: Int
    public var scannerName: String

    /// Original order (0x00401800): STR# 2002 #286 for a fail-if-scanned mission (nothing if Flags 0x0400), then the detected-contraband sentences.
    public var messages: [String] = []
}

extension ContrabandScan {
    /// Fails scan missions, then levies `ScanFine`. The `SmugPenalty` flood is left to the caller (`Diplomacy.recordSmuggling`).
    @discardableResult
    public static func scanPlayer(state: inout PlayerState, game: NovaGame, scannerGovt: Int,
                                  services: GameServices? = nil, scannerLabel: String? = nil) -> PlayerScanOutcome {
        var out = PlayerScanOutcome(scannerGovt: scannerGovt,
                                    scannerName: scannerLabel ?? game.govt(scannerGovt)?.displayName ?? "Patrol")
        let failIDs = state.activeMissions.map(\.missionID).filter { id in
            guard let m = game.mission(id), m.failIfScanned else { return false }
            let cargoType = state.activeMission(id)?.resolvedCargoType ?? m.cargoType
            return (state.cargo[cargoType] ?? 0) > 0 && game.isMissionCargoContraband(id, to: scannerGovt)
        }
        if !failIDs.isEmpty {
            let engine = StoryEngine(game: game, player: state, services: services)
            for id in failIDs { engine.failMission(id) }
            state = engine.player
            out.failedMissionIDs = failIDs
        }
        let hidden = failIDs.first.flatMap { game.mission($0)?.invisible } ?? false
        out.result = enforce(on: &state, game: game, govtID: scannerGovt, recordCrime: false)
        out.messages = scanLines(failed: !failIDs.isEmpty && !hidden, result: out.result, state: state,
                                 game: game, scanner: out.scannerName)
        return out
    }

    public static func scanLines(failed: Bool, result: ContrabandResult?, state: PlayerState,
                                 game: NovaGame, scanner: String) -> [String] {
        let text = OriginalText(game: game)
        var lines: [String] = []
        if failed { lines.append(text.misc(286)) }
        guard let result, result.foundContraband else { return lines }
        let pilot = state.shipAddressName(game: game)
        let fine = result.fine
        if !result.smugglingMissions.isEmpty {
            lines.append(text.scanDetected(scanner: scanner, pilot: pilot, finding: .missionCargo, fine: fine))
        }
        if let junkID = result.contrabandCargo.first, let junk = game.junk(junkID) {
            lines.append(text.scanDetected(scanner: scanner, pilot: pilot,
                                           finding: .junk(junk.runningTextName), fine: fine))
        } else if let outfitID = result.contrabandOutfits.first, let outfit = game.outfit(outfitID) {
            let count = state.outfits[outfitID] ?? 1
            lines.append(text.scanDetected(
                scanner: scanner, pilot: pilot,
                finding: .outfit(singular: outfit.lowercaseDisplayName, plural: outfit.lowercasePluralDisplayName,
                                 count: count), fine: fine))
        }
        return lines
    }
}
