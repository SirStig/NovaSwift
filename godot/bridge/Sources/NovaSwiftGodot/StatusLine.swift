// Status-line helpers: wording from `OriginalText`, buoy STR# 1000, `PersQuoteBroadcaster` (0x00433050), `RadarIFF` (0x00466030).

import Foundation
import NovaSwiftEngine
import NovaSwiftKit
import NovaSwiftStory

struct StatusLineState {
    /// Raw sim calls (buoy 0x1e0, `Q` 0x1f4, HailQuote 0x1a4, landing 0xfa/0x168); absent = 0xf0.
    var rawCalls: [String: Int] = [:]
    var busy = false
    var lowVolume = false
    var forceRoll = false
    let quotes = PersQuoteBroadcaster()

    mutating func note(_ line: String, rawCalls calls: Int) {
        guard calls > 0, !line.isEmpty else { return }
        if rawCalls.count > 48 { rawCalls.removeAll() }
        rawCalls[line] = calls
    }

    mutating func pop(_ line: String) -> Int { rawCalls.removeValue(forKey: line) ?? 0 }

    func resetForNewWorld() { quotes.reset() }
}

enum StatusLineBackend {
    /// 0x0044f3d0 (UI-11): sÿst buoy (STR# 1000, 0x1e0) else "Arriving..." (#43-49, #164/#165). Mirrors `GameContainerView.postArrivalLine`.
    static func arrival(game: NovaGame, pilot: PlayerState, systemID: Int, gateID: Int?,
                        abandonedFighters: Int) -> (text: String, rawCalls: Int)? {
        guard let system = game.system(systemID) else { return nil }
        if let buoy = game.systemMessageText(system.message) {
            return (buoy, OriginalText.Duration.buoy)
        }
        let gate = gateID.flatMap { game.spob($0) }
        let kind: OriginalText.GateKind? = gate.map { $0.isWormhole ? .wormhole : .hypergate }
        let hasStellars = system.spobs.contains { game.spob($0).map { !$0.isGate } ?? false }
        let line = OriginalText(game: game).arrival(system: system.displayName, player: pilot,
                                                    hasStellars: hasStellars, via: kind,
                                                    abandonedFighters: abandonedFighters) { Int.random(in: 0..<$0) }
        return (line, 0)
    }

    /// STR# #55-60. Mirrors `GameContainerView.postLaunchLine`.
    static func launch(game: NovaGame, pilot: PlayerState, spobID: Int) -> String {
        let name = game.spob(spobID)?.displayName ?? ""
        return OriginalText(game: game).launch(stellar: name, player: pilot) { Int.random(in: 0..<$0) }
    }
}
