import Foundation
import NovaSwiftKit

// MARK: - Exploration and nebula events (UI-04, OS-14)
// The original keeps one discovery level per system: 1 arrived or mission `X`, 2 landed or charted; NCB `E` tests > 0.
// Here: `exploredSystems`, `landedSystems`, `chartedSystems`.

extension StoryEngine {

    /// Fires nebula events and rerolls every AvailRandom (0x00458802). `via` = intermediate hops.
    public func playerJumped(toSystem systemID: Int, via hops: [Int] = []) {
        for hop in hops { exploreNebulae(containing: hop) }
        player.currentSystem = systemID
        player.exploredSystems.insert(systemID)
        exploreNebulae(containing: systemID)
        rerollMissionOffers()
        if let moved = refreshSystemState() { services?.movePlayer(toSystem: moved, keepPosition: true) }
    }

    /// Once per nebula per game, for rects inset 8 (0x00467bd0).
    public func exploreNebulae(_ systems: [Int]) {
        for s in systems { exploreNebulae(containing: s) }
    }

    func exploreNebulae(containing systemID: Int) {
        guard let sys = game.system(systemID) else { return }
        for neb in game.nebulae() where neb.width >= 1 && neb.height >= 1 {
            guard !(player.exploredNebulae?.contains(neb.id) ?? false),
                  evaluate(test: neb.activeOn) else { continue }
            guard sys.x >= neb.x + 8, sys.x <= neb.x + neb.width - 8,
                  sys.y >= neb.y + 8, sys.y <= neb.y + neb.height - 8 else { continue }
            player.exploredNebulae = (player.exploredNebulae ?? []).union([neb.id])
            Log.mission.notice("nebula \(neb.id, privacy: .public) reached at system \(systemID, privacy: .public)")
            apply(set: neb.onExplore, source: "nëbu \(neb.id) \"\(neb.name)\" OnExplore")
        }
    }

    /// ActiveOn holds and explored (0x004a51f0).
    public func exploredActiveNebulaIDs() -> Set<Int> {
        let explored = player.exploredNebulae ?? []
        return Set(game.nebulae().filter { explored.contains($0.id) && evaluate(test: $0.activeOn) }.map(\.id))
    }

    /// For outfits bought outside the engine.
    public static func exploreNebulae(_ systems: [Int], state: inout PlayerState, game: NovaGame) {
        guard !systems.isEmpty, game.nebulae().contains(where: { !$0.onExplore.isEmpty }) else { return }
        let engine = StoryEngine(game: game, player: state)
        engine.exploreNebulae(systems)
        state = engine.player
    }

    /// Nebula explored marks are session-only, so on pilot open explored systems rerun their OnExplore (0x00486ed0, 0x004ca120).
    public func pilotOpened() {
        player.exploredNebulae = nil
        let explored = game.systems().map(\.id).sorted().filter { id in
            isSystemVisible(id) && player.isSystemExplored(id)
        }
        exploreNebulae(explored)
    }

    /// 0 unknown, 1 visited or revealed, 2 landed or charted.
    public func discoveryLevel(_ systemID: Int) -> Int {
        player.discoveryLevel(systemID)
    }
}

extension PlayerState {
    public func discoveryLevel(_ systemID: Int) -> Int {
        if (landedSystems?.contains(systemID) ?? false) || isSystemCharted(systemID) { return 2 }
        return exploredSystems.contains(systemID) ? 1 : 0
    }

    /// Twins share one discovery level (0x0046b9b0, 0x00432470).
    public mutating func shareTwinDiscovery(_ map: ReputationMap) {
        func spread(_ set: Set<Int>) -> Set<Int> {
            var out = set
            for id in set { if let g = map.groups[id], g.count > 1 { out.formUnion(g) } }
            return out
        }
        let explored = spread(exploredSystems)
        if explored != exploredSystems { exploredSystems = explored }
        if let landed = landedSystems {
            let spreadLanded = spread(landed)
            if spreadLanded != landed { landedSystems = spreadLanded }
        }
        if let charted = chartedSystems {
            let spreadCharted = spread(charted)
            if spreadCharted != charted { chartedSystems = spreadCharted }
        }
    }
}

extension NovaGame {
    /// Non-empty Visibility test that is false, except the root of a fully hidden twin group the pilot is in (0x00448090).
    public func hiddenSystemIDs(for state: PlayerState) -> Set<Int> {
        var hidden = Set<Int>()
        for (id, test) in visibilityGatedSystems() where !NCBTest(test).evaluate(state) { hidden.insert(id) }
        if hidden.contains(state.currentSystem),
           StoryEngine.isForcedVisible(state.currentSystem, state: state, game: self) {
            hidden.remove(state.currentSystem)
        }
        return hidden
    }

    public func owningSystem(ofSpob spobID: Int, state: PlayerState) -> Int? {
        systemContaining(spob: spobID, hidden: hiddenSystemIDs(for: state))
    }
}
