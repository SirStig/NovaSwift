import Foundation
import NovaSwiftKit

extension World {
    /// UI-11: përs name (`+0xc8d0` != -1, name at `+0x624`), else class name (`shïp +0x6c`) or mission `ShipName`.
    public func broadcastLabel(of ship: Ship, game: NovaGame) -> String {
        if let pid = ship.personID, let pers = game.pers(pid), !pers.name.isEmpty { return pers.name }
        return OriginalAI.broadcastName(ship, game: game)
    }
}
