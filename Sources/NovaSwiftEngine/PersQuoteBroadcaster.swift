import Foundation
import NovaSwiftKit

/// përs HailQuote broadcast (0x00433050): per raw call, `Rand(140) == 0`, overlay free and 45 s since that ship's last quote (or forced by 0x0010). Snd 154 (0x00426d10).
/// Flags: 0x0020 disabled-only, 0x0004 grudge, 0x0008 likes, 0x0400 LinkMission offerable, 0x0800 mute in state 2, 0x0080 once, 0x1000-0x4000 by player AiType.
public final class PersQuoteBroadcaster {
    public static let oneIn = 140
    public static let restSeconds = 45.0
    public static let overlayFrames = 0x1a4
    /// snd 154 (0x00426d10)
    public static let announcementBeep = 154

    /// 0x00433050: 0x1000 mutes vs a player AiType-1 hull, 0x2000 AiType 2, 0x4000 above 2.
    public static func playerClassAllows(persFlags: UInt16, playerAIType: Int) -> Bool {
        if persFlags & 0x1000 != 0, playerAIType == 1 { return false }
        if persFlags & 0x2000 != 0, playerAIType == 2 { return false }
        if persFlags & 0x4000 != 0, playerAIType > 2 { return false }
        return true
    }

    private var clock = 0.0
    private var lastQuote: [Int: Double] = [:]
    private var quoted: Set<Int> = []
    public init() {}

    /// Entity ids are reused by a new world.
    public func reset() { lastQuote = [:]; quoted = [] }

    /// `roll` is uniform [0,1). Returns the quotes posted.
    @discardableResult
    public func step(world: World, game: NovaGame, elapsed: Double, barBusy: Bool,
                     grudge: (Int) -> Bool, hostile: (Ship) -> Bool, missionAvailable: (PersRes) -> Bool,
                     roll: () -> Double) -> [String] {
        clock += elapsed
        let calls = elapsed / OriginalClock.rawCallSeconds
        let chance = 1 - pow(Double(Self.oneIn - 1) / Double(Self.oneIn), calls)
        var out: [String] = []
        let playerAIType = game.ship(world.player.shipTypeID)?.inherentAI ?? 0
        for npc in world.npcs where npc.isAlive {
            guard let pid = npc.personID, let pers = game.pers(pid), pers.hailQuote >= 1,
                  world.canTarget(npc, by: world.player), !world.player.isEffectivelyCloaked else { continue }
            if npc.disabled != pers.hailQuoteWhenDisabled { continue }
            if npc.personFlags & 0x0800 != 0, world.originalAI.record(for: npc.entityID)?.state == OriginalAIState.departJump { continue }
            var forced = false
            if pers.hailQuoteWhenAttacking, !npc.disabled {
                guard !quoted.contains(npc.entityID), world.isThreatToPlayerSquad(npc) else { continue }
                forced = true
            }
            if pers.hailQuoteWhenGrudge, !grudge(pid) { continue }
            if pers.hailQuoteWhenLikes, hostile(npc) { continue }
            if pers.quoteOnce, quoted.contains(npc.entityID) { continue }
            if !Self.playerClassAllows(persFlags: pers.flags, playerAIType: playerAIType) { continue }
            let rested = clock > (lastQuote[npc.entityID] ?? -.infinity) + Self.restSeconds
            let idle = !barBusy && world.overlayTicks < 1
            guard forced || (idle && rested && roll() < chance) else { continue }
            if pers.noQuoteWithoutMission, !missionAvailable(pers) { continue }
            let quote = game.singleString(pers.hailQuote + 4999) ?? game.stringList(7101)?.string(at: pers.hailQuote)
            guard let quote, !quote.isEmpty else { continue }
            let text = quote.replacingOccurrences(of: "<OSN>", with: pers.name)
            world.postOverlayMessage(text, frames: Self.overlayFrames, beep: Self.announcementBeep)
            quoted.insert(npc.entityID)
            lastQuote[npc.entityID] = clock
            out.append(text)
        }
        return out
    }
}
