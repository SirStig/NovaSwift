import Foundation

/// Second Land press check (0x00457580; FL-12, UI-08).
public enum PlayerLanding {
    public static let perAxisSpeedLimit = OriginalClock.perSecond(0.75)
    /// 0x00459950
    public static let clearanceRange = 250.0

    public static func reach(radius: Double) -> Double { (radius * 2 * 1.75).rounded() }

    public static func inEnvelope(offset d: Vec2, radius: Double) -> Bool {
        let r = reach(radius: radius)
        return abs(d.x) < r && abs(d.y) < r
    }

    public static func isSlowEnough(_ velocity: Vec2) -> Bool {
        abs(velocity.x) <= perAxisSpeedLimit && abs(velocity.y) <= perAxisSpeedLimit
    }

    public static func inClearanceRange(offset d: Vec2) -> Bool {
        abs(d.x) < clearanceRange && abs(d.y) < clearanceRange
    }

    public struct TravelSlot: Sendable {
        public let id: Int
        public let position: Vec2
        public let canLand: Bool
        public let isGate: Bool
        /// +0x44: false if destroyed, or intact "land only when destroyed".
        public let available: Bool
        public init(id: Int, position: Vec2, canLand: Bool, isGate: Bool, available: Bool) {
            self.id = id; self.position = position; self.canLand = canLand
            self.isGate = isGate; self.available = available
        }
    }

    /// 500 px (0x00575750).
    public static let gateSearchRadiusSquared = 250_000.0

    /// 0x00462db0 (UI-06): first 16 nav slots only; first slot wins ties.
    public static func nearestTravelStellar(from position: Vec2, slots: [TravelSlot]) -> Int? {
        var best: Int?
        var bestD2 = -1.0
        for slot in slots.prefix(16) where slot.available && slot.canLand {
            let dx = position.x - slot.position.x, dy = position.y - slot.position.y
            let d2 = dx * dx + dy * dy
            if slot.isGate, !(d2 < gateSearchRadiusSquared) { continue }
            if bestD2 < 0 || d2 < bestD2 { best = slot.id; bestD2 = d2 }
        }
        return best
    }

    /// "slow down" shows only when speed is what stops the landing.
    public enum Prompt: Equatable, Sendable { case land, request, slowDown, none }

    public static func prompt(canLandNow: Bool, slowEnough: Bool, needsRequest: Bool, cloaked: Bool) -> Prompt {
        if canLandNow { return .land }
        if cloaked { return .none }
        if !slowEnough { return .slowDown }
        return needsRequest ? .request : .land
    }
}
