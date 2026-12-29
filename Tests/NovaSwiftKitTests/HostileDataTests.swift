import XCTest
import Foundation
@testable import NovaSwiftKit

/// Downloaded plug-ins are untrusted: bad bytes must throw, never trap, hang or exhaust memory.
final class HostileDataTests: XCTestCase {

    private struct RNG {
        var s: UInt64
        mutating func next(_ n: Int) -> Int {
            s ^= s << 13; s ^= s >> 7; s ^= s << 17
            return Int(s % UInt64(max(1, n)))
        }
    }

    private func be16(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 255), UInt8(v & 255)] }
    private func be32(_ v: Int) -> [UInt8] { be16(v >> 16 & 0xFFFF) + be16(v & 0xFFFF) }

    private func rle(_ w: Int, _ h: Int, _ bpp: Int, _ frames: Int, _ body: [UInt8]) -> Data {
        Data(be16(w) + be16(h) + be16(bpp) + be16(0) + be16(frames) + [UInt8](repeating: 0, count: 6) + body)
    }

    func testHugeSpriteHeadersAreRefused() {
        XCTAssertThrowsError(try RLED.decode(rle(4095, 4095, 16, 32767, be32(0))))
        XCTAssertThrowsError(try RLED.decodeMasks(rle(4095, 4095, 16, 32767, be32(0))))
        XCTAssertThrowsError(try RLE8.decode(rle(4095, 4095, 8, 32767, be32(0))))
    }

    func testEndlessRunsAreRefused() {
        let run: [UInt8] = be32(0x0100_0000) + be32(0x04FF_FFFF) + be32(0)
        XCTAssertThrowsError(try RLED.decode(rle(8, 8, 16, 1, run)))
        XCTAssertThrowsError(try RLE8.decode(rle(8, 8, 8, 1, run)))
    }

    /// 0x9B with a mask region size of -32768 once moved the cursor before the data.
    func testPictNegativeMaskRegionDoesNotTrap() {
        var b = be16(0) + be16(0) + be16(0) + be16(4) + be16(4) + [0x11, 0x01, 0x99]
        b += be16(4) + [UInt8](repeating: 0, count: 8 + 18) + be16(0x8000) + [UInt8](repeating: 0, count: 64)
        _ = try? PICT.decode(Data(b))
    }

    func testOverlappingResourcesCannotMultiplyMemory() throws {
        // 4,000 map entries that all point at one 1 MB blob.
        let n = 4000, blob = 1 << 20
        var map = [UInt8](repeating: 0, count: 24) + be16(28) + be16(28 + 10 + n * 12)
        map += be16(0) + Array("PICT".utf8) + be16(n - 1) + be16(10)
        for i in 0..<n { map += be16(i) + be16(0xFFFF) + be32(0) + be32(0) }
        let data = be32(blob) + [UInt8](repeating: 7, count: blob)
        let file = be32(16) + be32(16 + data.count) + be32(data.count) + be32(map.count) + data + map
        XCTAssertThrowsError(try ResourceFile.read(Data(file))) { XCTAssertTrue("\($0)".contains("overlap"), "\($0)") }
    }

    /// A picture id but no movie or flags fields: the loader does not pad dësc.
    func testShortDescriptionTrailerDoesNotTrap() {
        let r = DescRes(Resource(type: NovaType.desc, id: 128, data: Data(Array("Hi".utf8) + [0, 0x20, 0x01, 0])))
        XCTAssertEqual(r.text, "Hi"); XCTAssertEqual(r.pictureID, 0x2001); XCTAssertEqual(r.flags, 0)
    }

    // MARK: Fuzz

    private static let decoders: [(String, (Data) -> Void)] = [
        ("container", { _ = try? ResourceFile.read($0) }),
        ("rlëD", { _ = try? RLED.decode($0); _ = try? RLED.decodeMasks($0) }),
        ("rlë8", { _ = try? RLE8.decode($0) }),
        ("PICT", { _ = try? PICT.decode($0) }),
        ("cicn", { _ = try? CICN.decode($0) }),
        ("ppat", { _ = try? PixPat.decode($0) }),
        ("snd ", { if let s = try? SndDecoder.decode($0) { _ = s.wavData() } }),
        ("ini", { _ = IniStringOverrides.parse($0) }),
    ]

    private static let records: [(NovaSwiftKit.FourCharCode, (Resource) -> Void)] = [
        (NovaType.colr, { _ = ColrRes($0) }), (NovaType.char, { _ = CharRes($0) }), (NovaType.oops, { _ = OopsRes($0) }),
        (NovaType.junk, { _ = JunkRes($0) }), (NovaType.pers, { _ = PersRes($0) }), (NovaType.ditl, { _ = DITLRes($0) }),
        (NovaType.dlog, { _ = DLOGRes($0) }), (NovaType.intf, { _ = IntfRes($0) }), (NovaType.spin, { _ = SpinRes($0) }),
        (NovaType.shan, { _ = ShanRes($0) }), (NovaType.ship, { _ = ShipRes($0) }), (NovaType.nebula, { _ = NebuRes($0) }),
        (NovaType.syst, { _ = SystRes($0) }), (NovaType.roid, { _ = RoidRes($0) }), (NovaType.spob, { _ = SpobRes($0) }),
        (NovaType.outfit, { _ = OutfRes($0) }), (NovaType.govt, { _ = GovtRes($0) }), (NovaType.dude, { _ = DudeRes($0) }),
        (NovaType.fleet, { _ = FleetRes($0) }), (NovaType.weapon, { _ = WeapRes($0) }), (NovaType.boom, { _ = BoomRes($0) }),
        (NovaType.mission, { _ = MissionRes($0) }), (NovaType.cron, { _ = CronRes($0) }), (NovaType.rank, { _ = RankRes($0) }),
        (NovaType.desc, { _ = DescRes($0) }), (NovaType.strList, { _ = StringListRes($0) }),
    ]

    private func mutate(_ seed: [UInt8], _ rng: inout RNG) -> Data {
        var b = seed
        if rng.next(4) == 0, !b.isEmpty { b.removeLast(rng.next(b.count)) }
        guard !b.isEmpty else { return Data() }
        let edge: [UInt8] = [0, 1, 0x7F, 0x80, 0xFF]
        for _ in 0...rng.next(6) {
            // Mostly headers, where sizes and offsets live.
            let at = rng.next(rng.next(3) == 0 ? b.count : min(b.count, 80))
            b[at] = rng.next(2) == 0 ? edge[rng.next(edge.count)] : UInt8(rng.next(256))
        }
        return Data(b)
    }

    func testRecordsSurviveAnyLength() {
        var rng = RNG(s: 0x5EED)
        for (type, make) in Self.records {
            for n in Array(0..<64) + (0..<200).map({ _ in rng.next(2200) }) {
                let fill = rng.next(3)
                make(Resource(type: type, id: 128, data: Data((0..<n).map { _ in fill == 0 ? 0xFF : UInt8(rng.next(256)) })))
            }
        }
    }

    func testDecodersSurviveMutatedInput() throws {
        var rng = RNG(s: 0xBAD5EED)
        var seeds: [String: [[UInt8]]] = [
            "container": [[UInt8](ClassicForkBuilder.build(type: "shïp", resources: [(128, "A", Data([1, 2, 3])), (129, "B", Data([4]))]))],
            "rlëD": [[UInt8](rle(4, 4, 16, 2, be32(0x0100_0000) + be32(0x0200_0004) + be32(0x7C00_001F) + be32(0x0400_0004) + be32(0x7C00_001F) + be32(0)))],
            "rlë8": [[UInt8](rle(4, 4, 8, 2, be32(0x0100_0000) + be32(0x0200_0004) + be32(0x0102_0304) + be32(0x0400_0004) + be32(0) + be32(0)))],
        ]
        // Real records reach far deeper, when the stock data is present.
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let files = GameLibrary.discoverResourceFiles(in: repo.appendingPathComponent("data/base"))
        if !files.isEmpty {
            let all = try GameLibrary.merge(baseFiles: files)
            for (name, type) in [("rlëD", NovaType.rleD), ("PICT", NovaType.pict), ("cicn", NovaType.cicn),
                                 ("ppat", NovaType.ppat), ("snd ", NovaType.snd)] {
                seeds[name, default: []] += all.resources(of: type).map { [UInt8]($0.data) }
                    .filter { $0.count < 40_000 }.sorted { $0.count < $1.count }.prefix(12)
            }
        }
        for (name, decode) in Self.decoders {
            for seed in (seeds[name] ?? []) + [[UInt8](repeating: 0xFF, count: 200), (0..<300).map { _ in UInt8(rng.next(256)) }] {
                for _ in 0..<120 { decode(mutate(seed, &rng)) }
            }
        }
    }
}
