import Foundation

/// `Frame_MeasureFrameTiming` (0x00432ea0) floors a loop at 21 ms; one normalized tick is 1/30 s (scale 0.63).
/// Some rules run once per raw call unscaled, so they need ~1.587 runs per 30 Hz step.
public enum OriginalClock {
    public static let ticksPerSecond: Double = 30
    public static let rawCallSeconds: Double = 0.021
    public static let rawCallsPerSecond: Double = 1 / rawCallSeconds
    public static let rawCallTickScale: Double = 0.63

    @inlinable public static func perSecond(_ perTick: Double) -> Double { perTick * ticksPerSecond }
    @inlinable public static func perSecondSquared(_ perTick2: Double) -> Double {
        perTick2 * ticksPerSecond * ticksPerSecond
    }
    @inlinable public static func perTick(_ perSecond: Double) -> Double { perSecond / ticksPerSecond }
    @inlinable public static func perTickSquared(_ perSecond2: Double) -> Double {
        perSecond2 / (ticksPerSecond * ticksPerSecond)
    }
}

/// 21 ms accumulator: per-call rules run 1 or 2 times per step.
/// Hitch behaviour is open question Q-FL-13.
public struct RawCallCadence: Sendable {
    private var accumulator: Double = 0

    public init() {}

    public mutating func advance(_ dt: Double) -> Int {
        guard dt > 0 else { return 0 }
        accumulator += dt / OriginalClock.rawCallSeconds
        let calls = Int(accumulator.rounded(.down))
        accumulator -= Double(calls)
        return calls
    }
}
