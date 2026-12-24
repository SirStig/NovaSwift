import XCTest
@testable import NovaSwiftKit

/// The original reads these at 0x50/0x52/0x58/0x5A.
final class MissionFlagsRealDataTests: XCTestCase {

    private func stockGame() throws -> NovaGame {
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let base = repo.appendingPathComponent("data/base")
        let files = GameLibrary.discoverResourceFiles(in: base)
        guard !files.isEmpty else { throw XCTSkip("No stock data under data/base") }
        return NovaGame(try GameLibrary.merge(baseFiles: files))
    }

    func testStockMissionFlagsDecodeAtOriginalOffsets() throws {
        let missions = try stockGame().missions()
        XCTAssertGreaterThan(missions.count, 700)

        XCTAssertTrue(missions.contains { $0.flags1 != 0 })
        XCTAssertEqual(missions.filter(\.autoAbortWhenStarted).count, 44)
        let restricted = missions.filter { $0.availShipType >= 128 }
        XCTAssertEqual(restricted.count, 86,
                       "\(Dictionary(grouping: missions, by: \.availShipType).mapValues(\.count))")
        XCTAssertTrue(missions.contains { $0.refuseText > 0 })
        XCTAssertTrue(missions.allSatisfy { $0.flags2 & ~0x0007 == 0 })
    }
}
