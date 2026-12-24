import Foundation

// `chär`: a starting scenario. Big-endian offsets verified against stock #128 (362 bytes) and ResForge. EV Nova hides "." names when visible ones exist.

// MARK: Byte helpers (big-endian, bounds-safe) — file-local to avoid touching

@inline(__always) private func ci16(_ d: Data, _ off: Int) -> Int {
    guard off >= 0, off + 2 <= d.count else { return 0 }
    let base = d.startIndex + off
    let v = (Int(d[base]) << 8) | Int(d[base + 1])
    return v >= 0x8000 ? v - 0x10000 : v
}

@inline(__always) private func ci32(_ d: Data, _ off: Int) -> Int {
    guard off >= 0, off + 4 <= d.count else { return 0 }
    let b = d.startIndex + off
    let v = (UInt32(d[b]) << 24) | (UInt32(d[b + 1]) << 16) | (UInt32(d[b + 2]) << 8) | UInt32(d[b + 3])
    return Int(Int32(bitPattern: v))
}

@inline(__always) private func ccstr(_ d: Data, _ off: Int, _ maxLen: Int) -> String {
    guard off >= 0, off < d.count else { return "" }
    let start = d.startIndex + off
    let end = min(start + maxLen, d.endIndex)
    var bytes: [UInt8] = []
    var i = start
    while i < end {
        let b = d[i]
        if b == 0 { break }
        bytes.append(b)
        i += 1
    }
    return String(macRoman: bytes)
}

// MARK: chär — starting scenario / new-pilot template

public struct CharRes: Sendable {
    /// The negated value also applies to that govt's enemies.
    public struct GovtStatus: Hashable, Sendable {
        public let govt: Int
        public let status: Int
    }
    public struct IntroSlide: Hashable, Sendable {
        public let pictID: Int
        /// Despite the name, 60 ms ticks (stock 45 = 2.7 s).
        public let delaySeconds: Int
        /// `delay` × 60 ms, clamped 0...300 (0x004cd3b0, MS-22).
        public var duration: Double { Double(max(0, min(delaySeconds, 300))) * 0.06 }
    }

    public let id: Int
    public let name: String

    public let cash: Int
    public let shipID: Int
    public let startSystems: [Int]
    public let govtStatuses: [GovtStatus]
    public let kills: Int
    public let introSlides: [IntroSlide]
    public let introTextID: Int?
    public let onStart: String
    /// Bit 0x0001 = default character.
    public let flags: Int
    public let startDay: Int
    public let startMonth: Int
    public let startYear: Int
    public let datePrefix: String
    public let dateSuffix: String


    public var startingCredits: Int { cash }
    public var startingShip: Int { shipID }
    public var startingSystems: [Int] { startSystems }
    public var startingSystem: Int { startSystems.first ?? 128 }


    public var isDefault: Bool { (flags & 0x0001) != 0 }

    public var displayName: String {
        var n = name
        while n.hasPrefix(".") { n.removeFirst() }
        return n.isEmpty ? "Scenario \(id)" : n
    }

    public var isHidden: Bool { name.hasPrefix(".") }

    public init(_ r: Resource) {
        id = r.id
        name = r.name
        let d = r.data
        cash = ci32(d, 0)
        shipID = ci16(d, 4)
        // Start systems @6/8/10/12; < 128 unused.
        startSystems = (0..<4).map { ci16(d, 6 + $0 * 2) }.filter { $0 >= 128 }
        // Govt ids @14, statuses @22; -1 = unused.
        var statuses: [GovtStatus] = []
        for i in 0..<4 {
            let g = ci16(d, 14 + i * 2)
            if g >= 0 { statuses.append(GovtStatus(govt: g, status: ci16(d, 22 + i * 2))) }
        }
        govtStatuses = statuses
        kills = ci16(d, 30)
        // PICTs @32, delays @40; -1 = unused.
        var slides: [IntroSlide] = []
        for i in 0..<4 {
            let p = ci16(d, 32 + i * 2)
            if p >= 0 { slides.append(IntroSlide(pictID: p, delaySeconds: ci16(d, 40 + i * 2))) }
        }
        introSlides = slides
        let textID = ci16(d, 48)
        introTextID = textID >= 0 ? textID : nil
        onStart = ccstr(d, 50, 256)
        flags = ci16(d, 306)
        startDay = ci16(d, 308)
        startMonth = ci16(d, 310)
        startYear = ci16(d, 312)
        datePrefix = ccstr(d, 314, 16)
        dateSuffix = ccstr(d, 330, 16)
    }
}
