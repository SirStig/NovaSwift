import Foundation
import NovaSwiftKit

public enum SystemVisibility: Sendable {
    case unknown
    case chartered
    case adjacent
    case explored
}

/// Portable half of Apple's `NavigationModel`, so every frontend routes and reveals alike.
public struct StarMapNavigator {
    public let game: NovaGame
    public var hidden: Set<Int>
    /// Until set, hidden systems drop out instead of resolving to a visible twin.
    public var visibilityKnown: Bool

    public init(game: NovaGame, hidden: Set<Int> = [], visibilityKnown: Bool = false) {
        self.game = game
        self.hidden = hidden
        self.visibilityKnown = visibilityKnown
    }

    /// 0x0046b920 (D-7): a link to a hidden system leads to its visible twin, or nowhere.
    public func visibleNeighbors(_ id: Int) -> [Int] {
        var out: [Int] = []
        for n in game.systemNeighbors(id) {
            let r = visibilityKnown ? game.visibleTwin(of: n, hidden: hidden)
                                    : (hidden.contains(n) ? nil : n)
            if let r, r != id, !out.contains(r) { out.append(r) }
        }
        return out
    }

    public func resolveVisible(_ id: Int) -> Int? { game.visibleTwin(of: id, hidden: hidden) }

    public func isLinked(_ a: Int, _ b: Int) -> Bool { visibleNeighbors(a).contains(b) }

    public func canJump(from: Int, to: Int) -> Bool {
        game.systemNeighbors(from).contains(to) || visibleNeighbors(from).contains(to)
    }

    public func adjacentToExplored(_ explored: Set<Int>) -> Set<Int> {
        Set(explored.flatMap { visibleNeighbors($0) })
    }

    public func adjacentToKnown(explored: Set<Int>, charted: Set<Int>) -> Set<Int> {
        adjacentToExplored(explored.union(charted))
    }

    public static func visibility(of id: Int, explored: Set<Int>, adjacent: Set<Int>,
                                  charted: Set<Int>) -> SystemVisibility {
        if explored.contains(id) { return .explored }
        if charted.contains(id) { return .chartered }
        if adjacent.contains(id) { return .adjacent }
        return .unknown
    }

    /// Excludes `from`, ends at `to`.
    public func shortestPath(from: Int, to: Int) -> [Int]? {
        var cameFrom: [Int: Int] = [:]
        var frontier = [from]
        var visited: Set<Int> = [from]
        while !frontier.isEmpty {
            var next: [Int] = []
            for id in frontier {
                guard game.system(id) != nil else { continue }
                for link in visibleNeighbors(id) where !visited.contains(link) {
                    visited.insert(link)
                    cameFrom[link] = id
                    if link == to {
                        var path = [to]
                        var cursor = id
                        while cursor != from {
                            path.append(cursor)
                            cursor = cameFrom[cursor]!
                        }
                        return path.reversed()
                    }
                    next.append(link)
                }
            }
            frontier = next
        }
        return nil
    }

    /// 0 = up, clockwise; map y is down, so flip it.
    public static func outboundHeading(game: NovaGame, from: Int, to: Int) -> Double {
        guard let a = game.system(from), let b = game.system(to),
              a.x != b.x || a.y != b.y else { return 0 }
        return atan2(Double(b.x - a.x), Double(-(b.y - a.y)))
    }
}

extension World {
    /// 0x00465610: applies only with a non-gate stellar; measured from the system origin; refused while x² + y² <= r².
    public func isClearOfNoJumpZone(radius: Double) -> Bool {
        guard systemContext.bodies.contains(where: { !$0.isGate }) else { return true }
        let p = player.position
        return p.x * p.x + p.y * p.y > radius * radius
    }
}

public enum HyperspaceRefusal: Sendable {
    /// Silent: wreck, escape pod, disabled (0x0044c1a3) or tractor lock on another ship (0x00415b80).
    case silent
    /// STR# 2002 #42.
    case tooCloseToCentre
}

extension World {
    public func hyperspaceRefusal(noJumpRadius: Double) -> HyperspaceRefusal? {
        guard player.isAlive, !playerInEscapePod, !player.disabled else { return .silent }
        if let lock = player.velocityMatchTargetID, lock != player.entityID { return .silent }
        return isClearOfNoJumpZone(radius: noJumpRadius) ? nil : .tooCloseToCentre
    }
}
