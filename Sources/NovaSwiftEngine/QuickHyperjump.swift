import Foundation

/// `quickHyperjump` enhancement only. Each step, fly `intent`, draw `flash`/`streak`, loop charge while `chargeLoopSounding`, commit on `commit`.
/// Gate transport uses `init(flashOnly:)`.
public struct QuickHyperjump: Sendable {
    public enum Phase: Sendable { case align, accelerate, flash }

    /// Safety cap that forces the burst.
    public static let alignCapSeconds = 3.0
    public static let accelerateSeconds = 0.45
    public static let instantAccelerateSeconds = 0.18
    public static let flashRampSeconds = 0.14
    /// Multiples of top speed.
    public static let overspeedFactor = 4.0
    public static let arriveFadeSeconds = 0.35

    public private(set) var phase: Phase
    public private(set) var clock = 0.0
    public let outboundHeading: Double
    /// Fast jump (class Flags2 0x0020 / ModType 37) skips align.
    public let instant: Bool
    /// ModType 22; 1 = stock.
    public let speed: Double
    public private(set) var committed = false
    /// snd 128
    public private(set) var chargeLoopSounding: Bool

    public init(outboundHeading: Double, instant: Bool, speed: Double = 1) {
        self.outboundHeading = outboundHeading
        self.instant = instant
        self.speed = max(1, speed)
        phase = instant ? .accelerate : .align
        chargeLoopSounding = true
    }

    public init(flashOnly outboundHeading: Double) {
        self.outboundHeading = outboundHeading
        instant = true
        speed = 1
        phase = .flash
        chargeLoopSounding = false
    }

    public struct Frame {
        public var intent = ControlIntent()
        /// 0...1 before the Reduce Flashing cap; nil = leave alone.
        public var flash: Double?
        public var streakIntensity: Double?
        public var streakStretch = 1.0
        /// Spend fuel, swap system, start the fade.
        public var commit = false
        public var stopChargeLoop = false
    }

    /// Lifts the live player's speed cap during the burst.
    public mutating func step(dt: Double, player p: Ship) -> Frame {
        clock += dt
        var frame = Frame()
        frame.intent.desiredHeading = outboundHeading
        switch phase {
        case .align:
            let aimErr = abs(angleDelta(from: p.angle, to: outboundHeading))
            let settled = max(0.1, Double(p.stats.playerTurnDegPerTick) * .pi / 180 + 1e-6)
            if aimErr < settled || clock > Self.alignCapSeconds { enter(.accelerate) }

        case .accelerate:
            if abs(angleDelta(from: p.angle, to: outboundHeading)) < .pi / 2 { frame.intent.thrust = true }
            p.entryOverspeed = max(p.entryOverspeed, p.stats.maxSpeed * Self.overspeedFactor)
            p.entryOverspeedDecayPerSec = 0        // hold the boost through the launch
            frame.streakStretch = min(1 + clock * 12, 9)
            frame.streakIntensity = min(1, clock / 0.35)
            let length = instant ? Self.instantAccelerateSeconds : Self.accelerateSeconds
            if clock > length / speed { enter(.flash) }

        case .flash:
            let t = min(1, clock / Self.flashRampSeconds)
            frame.flash = t
            frame.streakIntensity = 1
            frame.streakStretch = 9
            if !committed, t >= 1 {
                committed = true
                chargeLoopSounding = false
                frame.commit = true
                frame.stopChargeLoop = true
            }
        }
        return frame
    }

    private mutating func enter(_ next: Phase) {
        phase = next
        clock = 0
    }
}
