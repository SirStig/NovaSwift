import Foundation

/// 0x00438db0: fog grows with squared distance and murk; sprite mixed to the background by level/32.
public enum MurkFog {
    public static func level(murk: Int, dx: Double, dy: Double) -> Int {
        guard murk > 0 else { return 0 }
        let ax = Double(Int(abs(dx))), ay = Double(Int(abs(dy)))
        let d = Int(Double(murk) * (ax * ax + ay * ay) * 1.2e-5)
        return max(0, min(31, d))
    }

    /// 0x0042e590: `trunc(murk × 0.9)` clamped 2-29, 0 for no murk.
    public static func backgroundLevel(murk: Int) -> Int {
        guard murk != 0 else { return 0 }
        return max(2, min(29, Int(Double(murk) * 0.9)))
    }
}
