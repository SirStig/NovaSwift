import XCTest
@testable import NovaSwiftKit

/// `nëbu` starts with BE int16 x, y, width, height in `sÿst` coordinates.
final class NebulaModelTests: XCTestCase {

    private func put16(_ buf: inout [UInt8], _ off: Int, _ val: Int) {
        let v = UInt16(bitPattern: Int16(truncatingIfNeeded: val))
        buf[off] = UInt8(v >> 8); buf[off + 1] = UInt8(v & 0xff)
    }

    func testHolpaNebulaDecodes() {
        var b = [UInt8](repeating: 0, count: 534)
        put16(&b, 0, 430); put16(&b, 2, 45); put16(&b, 4, 251); put16(&b, 6, 298)
        let n = NebuRes(Resource(type: NovaType.nebula, id: 128, name: "Holpa Nebula", data: Data(b)))
        XCTAssertEqual(n.x, 430)
        XCTAssertEqual(n.y, 45)
        XCTAssertEqual(n.width, 251)
        XCTAssertEqual(n.height, 298)
        XCTAssertEqual(n.name, "Holpa Nebula")
    }

    /// Negative origin, so decode signed.
    func testNegativeOriginNebulaDecodes() {
        var b = [UInt8](repeating: 0, count: 534)
        put16(&b, 0, -138); put16(&b, 2, -226); put16(&b, 4, 146); put16(&b, 6, 71)
        let n = NebuRes(Resource(type: NovaType.nebula, id: 131, name: "L-1551", data: Data(b)))
        XCTAssertEqual(n.x, -138)
        XCTAssertEqual(n.y, -226)
        XCTAssertEqual(n.width, 146)
        XCTAssertEqual(n.height, 71)
    }

    func testNebulaImageIDConvention() {
        let game = NovaGame(ResourceCollection())
        XCTAssertEqual(game.nebulaImageID(index: 0), 9502)  // Holpa
        XCTAssertEqual(game.nebulaImageID(index: 1), 9509)  // Obatta
        XCTAssertEqual(game.nebulaImageID(index: 2), 9516)  // Rochak
        XCTAssertEqual(game.nebulaImageID(index: 3), 9523)  // L-1551
    }
}
