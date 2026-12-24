import Foundation

/// UI-07: cycle 0x00461bd0 / 0x00461f60, nearest scans 0x00462bd0 / 0x00462850, no range limit.
/// Slot order (0x004254b0), not spawn order; ships in state 0x15 are skipped.
extension World {

    public func isInPlayerSquad(_ ship: Ship) -> Bool {
        guard let leader = ship.brain?.leaderID else { return false }
        if leader == Self.playerEntityID { return true }
        return self.ship(id: leader)?.brain?.leaderID == Self.playerEntityID
    }

    /// Slot order; squad and non-squad never mix.
    public func playerCycleCandidates(squad: Bool) -> [Ship] {
        npcs.filter { npc in
            npc.isAlive && !isEmergingFromGate(npc) && canTarget(npc, by: player)
                && isInPlayerSquad(npc) == squad
        }.sorted { $0.slot < $1.slot }
    }

    func isEmergingFromGate(_ npc: Ship) -> Bool {
        originalAI.record(for: npc.entityID)?.state == OriginalAIState.gateEmerge
    }

    /// Past the last ship it clears to "No Target".
    @discardableResult
    public func cyclePlayerTarget(forward: Bool = true, squad: Bool = false) -> Ship? {
        let order = playerCycleCandidates(squad: squad)
        let next: Ship?
        if let current = player.currentTargetID, let at = npcs.first(where: { $0.entityID == current })?.slot {
            // Resume from its slot even if it's no longer a candidate.
            next = forward ? order.first { $0.slot > at } : order.last { $0.slot < at }
        } else {
            next = forward ? order.first : order.last
        }
        guard let next else {
            player.currentTargetID = nil
            return nil
        }
        return selectTarget(id: next.entityID)
    }

    public var isAnyShipThreatToPlayerSquad: Bool {
        npcs.contains { $0.isAlive && isThreatToPlayerSquad($0) }
    }

    public enum IFFClass: Equatable, Sendable { case disabled, threat, squad, other }

    /// 0x00465f00: disabled grey, threat red, squad green, else blue. Government plays no part.
    public func radarIFFClass(of npc: Ship) -> IFFClass {
        if npc.disabled { return .disabled }
        if isThreatToPlayerSquad(npc) { return .threat }
        return isSquadForIFF(npc) ? .squad : .other
    }

    /// 0x0042ede0: disabled frames 12-15, squad 8-11, threat 0-3, else 4-7; squad is tested first.
    public func reticleClass(of npc: Ship) -> IFFClass {
        if npc.disabled { return .disabled }
        if isSquadForIFF(npc) { return .squad }
        return isThreatToPlayerSquad(npc) ? .threat : .other
    }

    private func isSquadForIFF(_ npc: Ship) -> Bool {
        guard let leader = npc.brain?.leaderID else { return false }
        if leader == Self.playerEntityID { return originalAI.record(for: npc.entityID)?.defenseHome == nil }
        return ship(id: leader)?.brain?.leaderID == Self.playerEntityID
    }

    /// 0x0040f6d0
    public func isThreatToPlayerSquad(_ npc: Ship) -> Bool {
        guard !npc.isPlayer, let rec = originalAI.record(for: npc.entityID) else { return false }
        return originalAI.isThreatToPlayerSquad(rec, ship: npc, host: WorldAIHost(world: self, ai: originalAI))
    }

    /// R key (0x00462bd0).
    @discardableResult
    public func selectNearestHostileThreat() -> Ship? {
        nearestOriginal { !$0.disabled && isThreatToPlayerSquad($0) }
    }

    /// Alt-R (0x00462850), disabled hulks included.
    @discardableResult
    public func selectNearestEngaged() -> Ship? {
        nearestOriginal(engaged: true) { _ in true }   // 0x00462850 also skips state 0x15
    }

    private func nearestOriginal(engaged: Bool = false, _ accept: (Ship) -> Bool) -> Ship? {
        let p = player.position
        let best = npcs.filter { npc in
            npc.isAlive && canTarget(npc, by: player) && !isInPlayerSquad(npc) && accept(npc)
                && !(engaged && isEmergingFromGate(npc))
        }.min { ($0.position - p).length < ($1.position - p).length }
        guard let best else { return nil }
        return selectTarget(id: best.entityID)
    }
}
