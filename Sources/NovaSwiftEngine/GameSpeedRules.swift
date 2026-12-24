import Foundation

/// Caps Lock 2x (`DAT_00596d34`): the original ticks the world twice per frame (0x00417600), and per-frame or wall-clock rules compensate. Generalised here to N.
public enum GameSpeedRules {
    public static let minimumMultiplier = 0.25
    public static let maximumMultiplier = 16.0

    /// In co-op the lobby multiplier wins and Caps Lock is ignored.
    public static func effectiveMultiplier(setting: Double, x2Flag: Bool, coopOverride: Double? = nil) -> Double {
        let raw = coopOverride ?? (setting * (x2Flag ? 2 : 1))
        return min(max(raw, minimumMultiplier), maximumMultiplier)
    }

    /// 0x00417600: on while the 2x cue (snd 129) sounds, else follows Caps Lock, but stays off for a jump begun at 1x (snd 128 sounding) with the nose within 10°.
    public static func x2Flag(capsLockOn: Bool, x2CueSounding: Bool, normalCueSounding: Bool,
                              headingWithinTenOfJump: Bool) -> Bool {
        if x2CueSounding { return true }
        guard capsLockOn else { return false }
        if headingWithinTenOfJump && normalCueSounding { return false }
        return true
    }

    /// 0x0044c8d0 / 0x0044f3d0: original uses 1.0, or 1.5 in 2x; this is (1 + N) / 2.
    public static func jumpProgressOffsetFactor(multiplier n: Double) -> Double { (1 + n) / 2 }

    /// 0x00433050: 1 / N for NPCs, 1 / jumpProgressOffsetFactor for the player's follower so it tracks the player's tunnel.
    public static func departureProgressScale(multiplier n: Double, followsPlayer: Bool) -> Double {
        followsPlayer ? 1 / jumpProgressOffsetFactor(multiplier: n) : 1 / max(n, minimumMultiplier)
    }

    /// The frame delta is clamped to 1/20 s, so a frame banks at most 1.5 N ticks.
    public static func catchupTickCap(multiplier n: Double, base: Int = 5) -> Int {
        max(base, Int((n * 1.5).rounded(.up)) + 1)
    }
}
