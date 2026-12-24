import Foundation
import NovaSwiftKit

extension World {
    /// OS-06: at the gate, facing its emergence angle (else random), half top speed. Returns the heading.
    @discardableResult
    public func placePlayerEmergingFromGate(_ gate: StellarBody) -> Double {
        let ang = gate.gateEmergeAngle ?? Double(rng.range(360)) * .pi / 180
        player.position = gate.position
        player.angle = ang
        player.velocity = Vec2.heading(ang) * (effectiveMaxSpeed(of: player) * 0.5)
        player.entryOverspeed = 0
        player.entryOverspeedDecayPerSec = 0
        return ang
    }
}
