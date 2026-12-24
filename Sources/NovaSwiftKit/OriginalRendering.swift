import Foundation

public enum OriginalRendering {

    // MARK: Ship tint (0x0046e470)

    /// 5 bits per channel; 32 is neutral, scale = v / 32.
    public struct Tint: Equatable, Sendable {
        public var r: Int, g: Int, b: Int
        public init(r: Int, g: Int, b: Int) { self.r = r; self.g = g; self.b = b }
        public static let neutral = Tint(r: 0x20, g: 0x20, b: 0x20)
        public var isNeutral: Bool { self == .neutral }
        /// Values above 32 would brighten in the original; a multiply blend can't, so cap at 1.
        public var multipliers: (r: Double, g: Double, b: Double) {
            (min(1, Double(max(0, r)) / 32), min(1, Double(max(0, g)) / 32), min(1, Double(max(0, b)) / 32))
        }
    }

    public static func tint(rgb555 v: Int) -> Tint {
        Tint(r: (v >> 10) & 0x1F, g: (v >> 5) & 0x1F, b: v & 0x1F)
    }

    /// Player: global paint (oütf ModType 43), never gövt colour. NPC: përs Color, else gövt ShipColor bytes shifted left 8 (any non-zero saturates).
    /// All-zero means neutral.
    public static func shipTint(isPlayer: Bool, paint555: Int?, persColor555: Int?,
                                govtShipColor: (r: Int, g: Int, b: Int)?) -> Tint {
        var t: Tint
        if isPlayer {
            t = paint555.map(tint(rgb555:)) ?? Tint(r: 0, g: 0, b: 0)
        } else if let p = persColor555 {
            t = tint(rgb555: p)
        } else if let c = govtShipColor {
            t = Tint(r: c.r << 8, g: c.g << 8, b: c.b << 8)
        } else {
            t = .neutral
        }
        if t.r == 0 && t.g == 0 && t.b == 0 { t = .neutral }
        return t
    }

    // MARK: Sprite frames (0x00475830)

    public static func wrappedFrame(_ index: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return max(0, index) % count
    }

    // MARK: Ambient starfield (0x0046ebf0 / 0x0046ee50 / 0x0042e590)

    public static func starCount(viewHeight: Double) -> Int {
        max(0, min(20, Int((viewHeight / 600 * 20).rounded())))
    }

    /// Random(35)·0.01 with the Parallax Starfield preference on. Each tick a star moves by -playerVelocity · factor.
    public static func starFactor(random35: Int, parallax: Bool) -> Double {
        parallax ? Double(random35) * 0.01 : 0
    }

    /// round(murk · 0.9) clamped 2...29; 0 is neutral. Stars are hidden while murk < 0.
    public static func starTint(rawMurk: Int) -> Int {
        guard rawMurk != 0 else { return 0x20 }
        return min(29, max(2, Int((Double(rawMurk) * 0.9).rounded())))
    }

    /// Wraps once the near edge is more than two star widths outside the view. nil = no wrap.
    public static func wrapStar(offset: Double, viewSize: Double, starSize: Double) -> Double? {
        let span = viewSize + 2 * starSize
        let edge = viewSize / 2 + offset
        if edge < -2 * starSize { return offset + span }
        if edge > span { return offset - span }
        return nil
    }

    // MARK: SWParticles (0x0047bdd0 / 0x0047c800 / 0x004abd8d)

    public static let particlePoolSize = 100_000

    /// `life` is in ticks: opaque above 32, then life/32, not drawn at <= 1.
    public static func particleAlpha(life: Int) -> Double {
        guard life > 1 else { return 0 }
        return life > 32 ? 1 : Double(life) / 32
    }

    // MARK: Pools (0x004af020)

    public static let shotPoolSize = 128
    public static let explosionPoolSize = 32
    public static let cargoBoxPoolSize = 64
    public static let podPoolSize = 32
    public static let smokePoolSize = 64
    public static let asteroidPoolSize = 16
}
