import Foundation

public struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64
    public init(seed: UInt64) { state = seed }

    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    public mutating func unit() -> Double {
        Double(next() >> 11) * (1.0 / 9_007_199_254_740_992.0)
    }

    public mutating func double(in range: ClosedRange<Double>) -> Double {
        range.lowerBound + unit() * (range.upperBound - range.lowerBound)
    }

    public mutating func int(in range: ClosedRange<Int>) -> Int {
        guard range.upperBound > range.lowerBound else { return range.lowerBound }
        let span = UInt64(range.upperBound - range.lowerBound + 1)
        return range.lowerBound + Int(next() % span)
    }
}

/// `NovaRandom_Range` (0x004683b0): Mac `Random()`, seed × 16807 mod (2³¹-1); low 16 bits (0x8000 reads 0), `(n × u) >> 16`.
/// Draw integer ranges where the original does, to stay in step.
public struct NovaRandom: RandomNumberGenerator {
    /// u32 at 0x007ccdd8.
    public private(set) var seed: UInt32

    public init(seed: UInt32) { self.seed = seed }

    public init(seed: UInt64) {
        self.init(seed: UInt32(truncatingIfNeeded: seed ^ (seed >> 32)))
    }

    /// Division-free form so seeds >= 2³¹ advance as in the exe.
    private mutating func step() {
        let lo = (seed & 0xFFFF) &* 16807
        let hi = (seed >> 16) &* 16807 &+ (lo >> 16)
        var x = (lo & 0xFFFF) &- 0x7FFF_FFFF &+ ((hi & 0x7FFF) << 16) &+ ((hi &* 2) >> 16)
        if x & 0x8000_0000 != 0 { x = x &+ 0x7FFF_FFFF }
        seed = x
    }

    /// 0x8000 reads as 0; the stored seed keeps it.
    private mutating func nextWord() -> UInt32 {
        step()
        let u = seed & 0xFFFF
        return u == 0x8000 ? 0 : u
    }

    /// `0..<n`, n 16-bit. `n == 0` reseeds from the clock in the exe; here returns 0, seed unchanged.
    public mutating func range(_ n: Int) -> Int {
        let bound = Int32(Int16(truncatingIfNeeded: n))
        guard bound != 0 else { return 0 }
        let product = bound &* Int32(nextWord())
        return Int(UInt32(bitPattern: product) >> 16)
    }

    public mutating func next() -> UInt64 {
        var r: UInt64 = 0
        for _ in 0..<4 { r = (r << 16) | UInt64(nextWord()) }
        return r
    }

    public mutating func unit() -> Double { Double(nextWord()) / 65536.0 }

    public mutating func double(in range: ClosedRange<Double>) -> Double {
        range.lowerBound + unit() * (range.upperBound - range.lowerBound)
    }

    public mutating func int(in range: ClosedRange<Int>) -> Int {
        guard range.upperBound > range.lowerBound else { return range.lowerBound }
        let span = range.upperBound - range.lowerBound + 1
        if span <= 0x7FFF { return range.lowerBound + self.range(span) }
        return range.lowerBound + Int(next() % UInt64(span))
    }
}
