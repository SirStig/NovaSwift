import XCTest
import NovaSwiftKit
@testable import NovaSwiftStory

final class OriginalMissionRealDataTests: XCTestCase {

    private func stockGame() throws -> NovaGame {
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let files = GameLibrary.discoverResourceFiles(in: repo.appendingPathComponent("data/base"))
        guard !files.isEmpty else { throw XCTSkip("No stock data under data/base") }
        return NovaGame(try GameLibrary.merge(baseFiles: files))
    }

    /// MS-03.
    func testVellosRanksReplaceEachOther() throws {
        let game = try stockGame()
        XCTAssertTrue(game.rank(131)?.permanent ?? false)
        let eng = StoryEngine(game: game, player: PlayerState(shipType: 128, currentSystem: 128))
        eng.apply(set: "K131")
        eng.apply(set: "L131 K132")
        XCTAssertEqual(eng.player.activeRanks, [132])
    }

    /// MS-14.
    func testDropBearSeasonIsSeasonal() throws {
        let game = try stockGame()
        let c = try XCTUnwrap(game.cron(156))
        let eng = StoryEngine(game: game, player: PlayerState(date: GameDate(day: 15, month: 6, year: 1180)))
        XCTAssertFalse(eng.dateInWindow(c))
        eng.player.date = GameDate(day: 15, month: 10, year: 1185)
        XCTAssertTrue(eng.dateInWindow(c))
    }

    /// MS-04.
    func testGenericMissionsComeBackAfterCompletion() throws {
        let game = try stockGame()
        let generic = game.missions().filter { $0.availBits.isEmpty && $0.availRandom > 0 && $0.availLocation == .missionComputer }
        XCTAssertGreaterThan(generic.count, 50)
    }

    func testLandingPreparesStockOffers() throws {
        let game = try stockGame()
        let earth = 128
        let sys = try XCTUnwrap(game.systemContaining(spob: earth))
        let eng = StoryEngine(game: game, player: PlayerState(shipType: 128, currentSystem: sys))
        let start = Date()
        eng.playerLanded(onSpob: earth)
        let offered = eng.missionsOffered(at: .missionComputer, spob: earth)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertFalse(offered.isEmpty)
        XCTAssertLessThan(elapsed, 2.0, "landing took \(elapsed) s")
        for m in offered { XCTAssertFalse(eng.resolvedName(for: m).contains("[Error]"), m.name) }
    }
}
