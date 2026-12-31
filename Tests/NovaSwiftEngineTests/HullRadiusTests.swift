import XCTest
import NovaSwiftKit
@testable import NovaSwiftEngine

final class HullRadiusTests: XCTestCase {
    private func game(declared: Int, frame: Int?) -> Galaxy {
        func bytes(_ count: Int, _ values: [Int: Int]) -> Data {
            var d = [UInt8](repeating: 0, count: count)
            for (at, v) in values { d[at] = UInt8(v >> 8); d[at + 1] = UInt8(v & 0xFF) }
            return Data(d)
        }
        var col = ResourceCollection()
        col.add(Resource(type: NovaType.shan, id: 128, name: "", data: bytes(200, [0: 1000, 4: 1, 6: declared, 8: declared])))
        if let frame {
            col.add(Resource(type: NovaType.rleD, id: 1000, name: "", data: bytes(16, [0: frame, 2: frame])))
        }
        return Galaxy(game: NovaGame(col))
    }

    func testRadiusComesFromTheSpriteWhenShanDeclaresNoSize() {
        XCTAssertEqual(game(declared: 0, frame: 314).hullRadius(128), 157)
    }

    func testPictHullsUseTheDeclaredSize() {
        XCTAssertEqual(game(declared: 48, frame: nil).hullRadius(128), 24)
    }
}
