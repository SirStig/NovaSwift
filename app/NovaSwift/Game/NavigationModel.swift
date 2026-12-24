import SwiftUI
import NovaSwiftKit
import NovaSwiftEngine

/// Map click arms a linked jump, Shift+click builds a route (UI-05); `autoRoutePlotting` plots to any system. One jump costs one jump of fuel however many hops (FL-06).
@MainActor
final class NavigationModel: ObservableObject {
    private(set) var game: NovaGame?
    @Published var currentSystemID: Int
    @Published var showingMap = false
    @Published private(set) var plan = StarMapRoute()
    var route: [Int] { plan.hops }
    var jumpArmed: Bool { plan.armed }
    /// Moves even when a click arms nothing. nil = current system.
    @Published var selectedSystemID: Int?
    var autoRoutePlotting = false
    @Published var maxJumpHops: Int = 1

    /// Systems hidden by `sÿst.Visibility` (story swaps twins at identical coordinates). Routing skips them; `canJump` deliberately ignores this so a stale set can't strand the player.
    @Published var hiddenSystems: Set<Int> = [] {
        didSet {
            visibilityKnown = true
            if hiddenSystems != oldValue { revalidateRoute() }
        }
    }
    private var visibilityKnown = false

    /// A link to a hidden system leads to its visible twin (0x0046b920).
    private func visibleNeighbors(_ id: Int) -> [Int] { navigator?.visibleNeighbors(id) ?? [] }

    private var navigator: StarMapNavigator? {
        game.map { StarMapNavigator(game: $0, hidden: hiddenSystems, visibilityKnown: visibilityKnown) }
    }

    /// 0x0046b920.
    func resolveVisible(_ id: Int) -> Int? {
        guard let navigator else { return hiddenSystems.contains(id) ? nil : id }
        return navigator.resolveVisible(id)
    }

    /// 0x00432470: hidden hops swap to their twin or cut the route.
    func revalidateRoute() {
        plan.revalidate(isVisible: { !hiddenSystems.contains($0) }, resolveVisible: { resolveVisible($0) })
    }

    /// Doesn't survive a jump; reattach on rebuild.
    private(set) weak var ship: Ship?
    func attachShip(_ ship: Ship?) { self.ship = ship }

    var currentFuel: Double { ship?.fuel ?? 0 }
    var shipMaxFuel: Double { ship?.maxFuel ?? 0 }
    var availableJumps: Int { Int((currentFuel / ShipFuel.perJump).rounded(.down)) }
    /// The original debits 100 once, after the multi-jump loop.
    func canAfford(hops: Int) -> Bool { hops > 0 && availableJumps >= 1 }
    var nextJumpHopCount: Int { jumpArmed ? min(maxJumpHops, route.count) : 0 }

    init(game: NovaGame?, startSystemID: Int) {
        self.game = game
        self.currentSystemID = startSystemID
    }

    func configure(game: NovaGame?, startSystemID: Int) {
        self.game = game
        self.currentSystemID = startSystemID
        self.plan = StarMapRoute()
        self.selectedSystemID = nil
    }

    var current: SystRes? { game?.system(currentSystemID) }
    func systems() -> [SystRes] { game?.systems() ?? [] }
    func system(_ id: Int) -> SystRes? { game?.system(id) }

    func neighbors() -> [SystRes] {
        visibleNeighbors(currentSystemID).compactMap { game?.system($0) }
    }

    func canJump(to id: Int) -> Bool {
        navigator?.canJump(from: currentSystemID, to: id) ?? false
    }

    var destinationID: Int? { route.last }

    /// Returns false if unreachable; the current system clears the course.
    @discardableResult
    func plotCourse(to id: Int) -> Bool {
        selectedSystemID = id
        guard id != currentSystemID else { plan.clear(); return true }
        guard let path = shortestPath(from: currentSystemID, to: id) else { return false }
        plan.set(path, cap: false)
        return true
    }

    func click(system id: Int) {
        selectedSystemID = id
        plan.click(id, current: currentSystemID, linked: isLinked)
    }

    /// At most 31 hops.
    func shiftClick(system id: Int) {
        selectedSystemID = id
        plan.shiftClick(id, current: currentSystemID, linked: isLinked)
    }

    func extendsRouteTail(_ id: Int) -> Bool {
        guard let tail = route.last, route.count < StarMapRoute.maxHops,
              id != currentSystemID, !route.contains(id) else { return false }
        return isLinked(tail, id) && !isLinked(currentSystemID, id)
    }

    /// 0x0044b120.
    @discardableResult
    func cycleHyperspaceLink(forward: Bool = true) -> Bool {
        let links = Array(visibleNeighbors(currentSystemID).prefix(16))
        guard !links.isEmpty else { return false }
        let at = jumpArmed ? route.first.flatMap { links.firstIndex(of: $0) } : nil
        let next = at.map { (($0 + (forward ? 1 : links.count - 1)) % links.count) } ?? (forward ? 0 : links.count - 1)
        click(system: links[next])
        return true
    }

    /// 0x004a8080.
    @discardableResult
    func rearmRoute() -> Bool { plan.sync(current: currentSystemID, linked: isLinked) }

    @discardableResult
    func selectHyperspace() -> Bool { plan.selectHyperspace(current: currentSystemID, linked: isLinked) }

    func clearCourse() { plan.clear() }

    func disarmJump() { plan.disarm() }

    private func isLinked(_ a: Int, _ b: Int) -> Bool { visibleNeighbors(a).contains(b) }

    @discardableResult
    func jumpAlongRoute() -> Bool {
        let hops = nextJumpHopCount
        guard canAfford(hops: hops), let ship else { return false }
        _ = ship.consumeJumpFuel()
        let dest = route[hops - 1]
        plan.arrive(at: dest, crossing: hops, linked: isLinked)
        currentSystemID = dest
        selectedSystemID = nil
        showingMap = false
        return true
    }

    /// If the route changed mid-animation it's just cleared. False (nothing spent) without fuel.
    @discardableResult
    func commitArrival(at dest: Int, hops: Int) -> Bool {
        guard hops > 0, canAfford(hops: hops), let ship else { return false }
        _ = ship.consumeJumpFuel()
        plan.arrive(at: dest, crossing: hops, linked: isLinked)   // a route that drifted under us is kept, disarmed
        currentSystemID = dest
        selectedSystemID = nil
        showingMap = false
        return true
    }

    func adjacentToExplored(_ explored: Set<Int>) -> Set<Int> {
        Set(explored.flatMap { visibleNeighbors($0) })
    }

    /// Charted systems project a frontier too, so bought maps don't dead-end.
    func adjacentToKnown(explored: Set<Int>, charted: Set<Int>) -> Set<Int> {
        adjacentToExplored(explored.union(charted))
    }

    /// `charted`: map outfit reveals (oütf ModType 16).
    func visibility(of id: Int, explored: Set<Int>, adjacent: Set<Int>, charted: Set<Int>) -> SystemVisibility {
        StarMapNavigator.visibility(of: id, explored: explored, adjacent: adjacent, charted: charted)
    }

    @discardableResult
    func jump(to id: Int) -> Bool {
        guard canJump(to: id) else { return false }
        plan.arrive(at: id, linked: isLinked)
        currentSystemID = id
        selectedSystemID = nil
        showingMap = false
        return true
    }

    /// No fuel or link needed. The course is kept (0x00457580).
    @discardableResult
    func arriveViaGate(at dest: Int) -> Bool {
        plan.arriveViaGate(at: dest, linked: isLinked)
        currentSystemID = dest
        selectedSystemID = nil
        showingMap = false
        return true
    }

    private func shortestPath(from: Int, to: Int) -> [Int]? { navigator?.shortestPath(from: from, to: to) }
}
