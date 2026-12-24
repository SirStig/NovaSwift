import Foundation

// Settings rules shared by the Apple app and the Godot bridge; UI strings stay in the frontends.

/// Raw values are saved in settings.
public enum GameDifficulty: String, Codable, CaseIterable, Sendable {
    case veryEasy, easy, normal, hard

    public var playerDamageScale: Double {
        switch self {
        case .veryEasy: return 0.3
        case .easy: return 0.6
        case .normal: return 1.0
        case .hard: return 1.5
        }
    }
}

/// Raw values are saved in settings.
public enum SystemTrafficLevel: String, Codable, CaseIterable, Sendable {
    case original, authentic, normal, bustling

    public var spawnModel: Spawner.SpawnModel { self == .original ? .original : .port }

    /// Also inversely scales spawn and fleet intervals.
    public var populationScale: Double {
        switch self {
        case .original, .normal: return 1.0
        case .authentic: return 0.55
        case .bustling: return 1.35
        }
    }
}

public enum GameSpeedSetting: String, Codable, CaseIterable, Sendable {
    case x0_5, x1, x1_5, x2, x4, x8

    public var multiplier: Double {
        switch self {
        case .x0_5: return 0.5
        case .x1: return 1.0
        case .x1_5: return 1.5
        case .x2: return 2.0
        case .x4: return 4.0
        case .x8: return 8.0
        }
    }
}

/// Rows as `CIColorMatrix` vectors: `out.r = dot(rVector, rgba)`.
public enum ColorblindFilter: String, Codable, CaseIterable, Sendable {
    case none, protanopia, deuteranopia, tritanopia

    public var matrixRows: [[Double]]? {
        let k = 0.5
        switch self {
        case .none: return nil
        case .protanopia, .deuteranopia:
            return [[1, 0, 0, 0], [0, 1, 0, 0], [k, -k, 1, 0], [0, 0, 0, 1]]
        case .tritanopia:
            return [[1, 0, 0, 0], [-k, 1, k, 0], [0, 0, 1, 0], [0, 0, 0, 1]]
        }
    }
}

/// Original (0x00457580), or with `forgivingLanding` radius + 70 at 130 px/s (FL-12).
public struct LandingRules: Equatable, Sendable {
    public var forgiving: Bool
    public init(forgiving: Bool) { self.forgiving = forgiving }

    /// px/s; the original is per-axis 0.75 px/tick.
    public var speedLimit: Double { forgiving ? 130 : PlayerLanding.perAxisSpeedLimit }

    public func reach(radius: Double) -> Double {
        forgiving ? radius + 70 : PlayerLanding.reach(radius: radius)
    }

    public func isSlowEnough(_ velocity: Vec2) -> Bool {
        forgiving ? velocity.length <= speedLimit : PlayerLanding.isSlowEnough(velocity)
    }

    public func inReach(offset d: Vec2, radius: Double) -> Bool {
        let r = reach(radius: radius)
        return forgiving ? d.length <= r : abs(d.x) < r && abs(d.y) < r
    }

    /// `offset` is body minus ship.
    public func canLand(offset d: Vec2, radius: Double, velocity: Vec2, cleared: Bool, cloaked: Bool) -> Bool {
        if forgiving { return d.length <= reach(radius: radius) && velocity.length <= speedLimit }
        let r = reach(radius: radius)
        return abs(d.x) < r && abs(d.y) < r
            && abs(velocity.x) <= speedLimit && abs(velocity.y) <= speedLimit
            && cleared
            && !cloaked                 // a cloaked ship is refused (STR# 2002 #73)
    }
}

public enum AutoLandPilot {
    public enum Step: Equatable {
        case arrived
        case fly(ControlIntent)
    }

    public static func step(player p: Ship, body: StellarBody, rules: LandingRules, cleared: Bool) -> Step {
        let to = body.position - p.position
        let dist = to.length
        let reach = min(body.radius + 55, rules.reach(radius: body.radius))
        let speed = p.velocity.length
        if rules.canLand(offset: to, radius: body.radius, velocity: p.velocity, cleared: cleared,
                         cloaked: p.isEffectivelyCloaked) {
            return .arrived
        }
        var i = ControlIntent()
        i.desiredHeading = atan2(to.x, to.y)   // 0 = +y (up), clockwise, matches the engine
        var da = (i.desiredHeading! - p.angle).truncatingRemainder(dividingBy: 2 * .pi)
        if da > .pi { da -= 2 * .pi }
        if da < -.pi { da += 2 * .pi }
        let aligned = abs(da) < 0.5
        if dist > reach * 1.8 {
            if aligned { i.thrust = true }             // cruise in while pointed at it
        } else if speed > rules.speedLimit * 0.75 {
            let retro = p.velocity.angle + .pi
            i.desiredHeading = retro
            i.thrust = abs(angleDelta(from: p.angle, to: retro)) < 0.3
        } else if aligned && dist > reach {
            i.thrust = true                            // nudge the last stretch
        }
        return .fly(i)
    }
}

extension World {
    public func nearestFirstCycleCandidates() -> [Int] {
        let p = player.position
        var others: [(id: Int, dist: Double)] = []
        var escorts: [(id: Int, dist: Double)] = []
        for npc in npcs where npc.isAlive && canTarget(npc, by: player) {
            let d = (npc.position - p).length
            guard d <= World.targetLockRange else { continue }
            if isPlayerEscort(npc) {
                escorts.append((npc.entityID, d))
            } else {
                others.append((npc.entityID, d))
            }
        }
        let byDistance: ((id: Int, dist: Double), (id: Int, dist: Double)) -> Bool = { $0.dist < $1.dist }
        return (others.sorted(by: byDistance) + escorts.sorted(by: byDistance)).map(\.id)
    }

    @discardableResult
    public func cycleNearestFirst(reverse: Bool) -> Ship? {
        let candidates = nearestFirstCycleCandidates()
        guard !candidates.isEmpty else { return nil }
        let currentIdx = candidates.firstIndex { $0 == player.currentTargetID }
        let step = reverse ? -1 : 1
        let next = ((currentIdx.map { $0 + step } ?? 0) % candidates.count + candidates.count) % candidates.count
        return selectTarget(id: candidates[next])
    }
}
