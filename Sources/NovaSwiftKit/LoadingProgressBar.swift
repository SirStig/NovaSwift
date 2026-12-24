import Foundation

/// `FUN_004ab1b0` / 0x004ab3d0. Outline ProgOutline; fill ProgBright inset 2, ProgDim frame inset 1, rest black. `fillRight = floor(left + 1 + done/total · 198)` (constant, not rect width), capped at right - 1; total = shïp count. Opens 1 px each way per 2 ticks.
public enum LoadingProgressBar {
    public static let fillSpan = 198.0
    public static let openingTicksPerStep = 2

    public static func fillRight(left: Int, right: Int, done: Double, total: Double) -> Int {
        let frac = total > 0 ? done / total : 0
        let f = Int((Double(left + 1) + frac * fillSpan).rounded(.down))
        return min(f, right - 1)
    }

    /// nil once fully open.
    public static func openingExtent(top: Int, bottom: Int, step: Int) -> (top: Int, bottom: Int)? {
        let mid = top + (bottom - top) / 2
        let t = mid - step, b = mid + step
        guard t > top || b < bottom else { return nil }
        return (max(t, top), min(b, bottom))
    }
}
