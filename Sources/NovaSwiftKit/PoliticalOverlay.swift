import Foundation

/// Show Borders overlay as the original builds it (0x004a9d10, 0x004a9d50, 0x004aa070, 0x004aa2f3, 0x004aa620): 2 px cells, four (govt, strength) slots, each cell shows the strongest.
/// Disc radius round(22/zoom)+12 cells (round(11/zoom)+9 for Flags2 0x0002), strength (r²-d²)×0.2×zoom (0.4 small), 1...255. Allies share a slot.
public struct PoliticalOverlay {
    public struct Disc: Sendable {
        public var cellX: Int, cellY: Int
        public var govt: Int
        public var small: Bool
        public init(cellX: Int, cellY: Int, govt: Int, small: Bool) {
            self.cellX = cellX; self.cellY = cellY; self.govt = govt; self.small = small
        }
    }

    public static let cellSize = 2
    public static let slots = 4

    public let width: Int, height: Int
    /// width × height × slots; govt -1 = empty.
    public private(set) var govts: [Int]
    public private(set) var strengths: [Int]

    public init(width: Int, height: Int) {
        self.width = max(0, width); self.height = max(0, height)
        govts = Array(repeating: -1, count: self.width * self.height * Self.slots)
        strengths = Array(repeating: 0, count: self.width * self.height * Self.slots)
    }

    public static func radius(zoom: Double, small: Bool) -> Int {
        small ? Int((11 / zoom).rounded()) + 9 : Int((22 / zoom).rounded()) + 12
    }

    public mutating func paint(_ disc: Disc, zoom: Double, allied: (Int, Int) -> Bool) {
        let r = Self.radius(zoom: zoom, small: disc.small)
        let factor = (disc.small ? 0.4 : 0.2) * zoom
        let r2 = r * r
        let y0 = max(0, disc.cellY - r), y1 = min(height - 1, disc.cellY + r)
        let x0 = max(0, disc.cellX - r), x1 = min(width - 1, disc.cellX + r)
        guard y0 <= y1, x0 <= x1 else { return }
        for y in y0...y1 {
            let dy = y - disc.cellY
            for x in x0...x1 {
                let dx = x - disc.cellX
                let d2 = dx * dx + dy * dy
                guard d2 < r2 else { continue }
                let s = min(255, max(1, Int(Double(r2 - d2) * factor)))
                blend(x, y, govt: disc.govt, strength: s, allied: allied)
            }
        }
    }

    private mutating func blend(_ x: Int, _ y: Int, govt: Int, strength: Int, allied: (Int, Int) -> Bool) {
        let base = (y * width + x) * Self.slots
        for i in 0..<Self.slots where govts[base + i] >= 0 && allied(govts[base + i], govt) {
            strengths[base + i] = max(strengths[base + i], strength)
            return
        }
        for i in 0..<Self.slots where govts[base + i] < 0 {
            govts[base + i] = govt; strengths[base + i] = strength
            return
        }
        var weakest = 0
        for i in 1..<Self.slots where strengths[base + i] < strengths[base + weakest] { weakest = i }
        govts[base + weakest] = govt; strengths[base + weakest] = strength
    }

    public func strongest(_ x: Int, _ y: Int) -> (govt: Int, strength: Int)? {
        let base = (y * width + x) * Self.slots
        var best: (Int, Int)?
        for i in 0..<Self.slots where govts[base + i] >= 0 {
            if best == nil || strengths[base + i] > best!.1 { best = (govts[base + i], strengths[base + i]) }
        }
        return best.map { (govt: $0.0, strength: $0.1) }
    }

    /// Govt colour × strength × 0.5 / 255; empty cells transparent.
    public func rgba(color: (Int) -> (r: Int, g: Int, b: Int)) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                guard let s = strongest(x, y) else { continue }
                let c = color(s.govt)
                let k = Double(s.strength) * 0.5 / 255
                let o = (y * width + x) * 4
                out[o] = UInt8(min(255, Double(c.r) * k))
                out[o + 1] = UInt8(min(255, Double(c.g) * k))
                out[o + 2] = UInt8(min(255, Double(c.b) * k))
                out[o + 3] = 255
            }
        }
        return out
    }
}


extension PoliticalOverlay {
    public static func allied(_ game: NovaGame, _ a: Int, _ b: Int) -> Bool {
        a == b || (game.govt(a)?.allies.contains(b) ?? false) || (game.govt(b)?.allies.contains(a) ?? false)
    }

    /// 0x004a9d50: one disc per co-located group, known systems with govt >= 128, Flags2 0x0004 clear and a usable stellar.
    public static func discs(game: NovaGame, systems: [SystRes], isKnown: (SystRes) -> Bool,
                             hasUsableStellar: (SystRes) -> Bool, plot: (Int, Int) -> (x: Double, y: Double)) -> [Disc] {
        var out: [Disc] = []
        var seen = Set<[Int]>()
        for s in systems {
            guard s.government >= 128, isKnown(s), let g = game.govt(s.government), g.flags2 & 0x0004 == 0,
                  hasUsableStellar(s), seen.insert([s.x, s.y]).inserted else { continue }
            let p = plot(s.x, s.y)
            out.append(Disc(cellX: Int(p.x) / cellSize, cellY: Int(p.y) / cellSize,
                            govt: s.government, small: g.flags2 & 0x0002 != 0))
        }
        return out
    }

    public static func build(width: Int, height: Int, unitsPerPixel: Double, discs: [Disc], game: NovaGame) -> PoliticalOverlay {
        var grid = PoliticalOverlay(width: width, height: height)
        for d in discs { grid.paint(d, zoom: unitsPerPixel) { allied(game, $0, $1) } }
        return grid
    }

    public func rgba(game: NovaGame) -> [UInt8] {
        rgba { id in
            let c = game.govt(id)?.mapColor
            return (Int(c?.r ?? 0), Int(c?.g ?? 0), Int(c?.b ?? 0))
        }
    }
}
