import Foundation

/// 0x0043b670 → 0x004619b0: truncating arctan table, up to 2° off (C-1).
public enum OriginalMath {

    /// `trunc(atan(i × 0.01) × 57.2957795)` (0x00461830).
    static let atanTable: [Int] = (0...100).map {
        Int((atan(Double($0) * 0.01) * 57.2957795).rounded(.towardZero))
    }

    /// Bearing of `(-dx, -dy)` in screen space (+y down), 0 = up, clockwise; callers pass `p1 - p2`.
    public static func angleFromVector(dx: Float, dy: Float) -> Int {
        if dx == 0 && dy == 0 { return 0 }
        let ax = Double(abs(dx)), ay = Double(abs(dy))
        let steep = ax < ay
        let ratio = steep ? ax / ay : ay / ax
        let i = min(1023, max(0, Int((ratio * 100).rounded(.towardZero))))
        var u = atanTable[min(i, 100)]
        if steep { u = 90 - u }
        if dx < 0 && dy >= 0 { u = 180 - u }
        if dx < 0 && dy < 0 { u += 180 }
        if dx >= 0 && dy < 0 { u = -u }
        var b = u - 90
        if b < 0 { b = u + 270 }
        if b > 359 { b -= 360 }
        return b
    }

    /// Engine +y up; whole degrees, 0 = up, clockwise.
    public static func bearing(from a: Vec2, to b: Vec2) -> Int {
        angleFromVector(dx: Float(a.x - b.x), dy: Float(b.y - a.y))
    }

    public static func bearingRadians(from a: Vec2, to b: Vec2) -> Double {
        Double(bearing(from: a, to: b)) * .pi / 180
    }

    public static func bearingRadians(of v: Vec2) -> Double {
        bearingRadians(from: Vec2(), to: v)
    }
}
