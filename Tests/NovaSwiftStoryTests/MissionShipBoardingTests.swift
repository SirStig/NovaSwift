import XCTest
import NovaSwiftKit
import NovaSwiftEngine
@testable import NovaSwiftStory

final class MissionShipBoardingTests: XCTestCase {
    private let missionID = 710

    private func makeFlight(cargoQty: Int = 0) -> (StoryEngine, LoggingGameServices, World, Ship) {
        var strings = [String](repeating: "", count: 130)
        strings[105] = "You retrieved "
        strings[106] = "the"
        strings[107] = "from this ship."
        strings[129] = "You can't board this ship."
        let cargo = [String](repeating: "goods", count: 16) + ["*information"]
        let spec = MissionSpec(id: missionID, returnStellar: 421, cargoType: 16, cargoQty: cargoQty,
                               cargoPickup: 2, cargoDropoff: 1, shipCount: 1, shipGoal: 2,
                               canAbort: false, onShipDone: "b701")
        let game = makeGame([spec.resource(), shipResource(id: 128, cargo: 100),
                             stringListResource(2002, strings), stringListResource(4001, cargo)])
        let services = LoggingGameServices()
        let engine = StoryEngine(game: game, player: PlayerState(shipType: 128, currentSystem: 128),
                                 services: services, seed: 1)
        XCTAssertTrue(engine.accept(missionID))

        let stats = ShipStats(maxSpeed: 300, acceleration: 200, turnRate: 3)
        let world = World(player: Ship(name: "Player", stats: stats))
        world.galaxy = Galaxy(game: game)
        let target = Ship(name: "Raider", stats: stats, position: Vec2(50, 0))
        target.maxArmor = 100
        target.armor = 10
        target.disabled = true
        target.missionID = missionID
        target.missionShipGoal = .board
        world.addNPC(target)
        _ = world.drainEvents()
        return (engine, services, world, target)
    }

    private func board(_ engine: StoryEngine, _ world: World) -> FlightPlunder.Boarding {
        let result = FlightPlunder().board(world: world, game: engine.game, pilot: &engine.player)
        for case let .missionShipGoalReached(id, _, goal, _) in world.drainEvents() {
            FlightMissions.shipGoalReached(engine: engine, missionID: id, goal: goal)
        }
        return result
    }

    func testRunningMissionsShipSkipsThePlunderWindow() {
        let (engine, services, world, _) = makeFlight()
        XCTAssertEqual(board(engine, world), .missionShip)
        XCTAssertTrue(services.log.contains("overlay: You retrieved information from this ship."), "\(services.log)")
        XCTAssertTrue(engine.player.isBitSet(701))

        services.log.removeAll()
        XCTAssertEqual(board(engine, world), .missionShip, "still no plunder window the second time")
        XCTAssertFalse(services.log.contains { $0.contains("You retrieved") })
    }

    func testOtherShipsOfARunningMissionAreNotPlunderedEither() {
        let (engine, _, world, target) = makeFlight()
        target.missionShipGoal = MissionShipGoal.none
        XCTAssertEqual(board(engine, world), .missionShip)
        XCTAssertFalse(engine.player.isBitSet(701))
    }

    func testFailedMissionsShipIsPlundered() {
        let (engine, _, world, _) = makeFlight()
        engine.failMission(missionID)
        XCTAssertEqual(board(engine, world), .window)
        XCTAssertFalse(engine.player.isBitSet(701))
    }

    func testShipCanBeBoardedAgainOnceTheHoldHasRoom() {
        let (engine, _, world, _) = makeFlight(cargoQty: 40)
        engine.player.cargo[0] = 90
        XCTAssertEqual(board(engine, world), .missionShip)
        XCTAssertFalse(engine.player.isBitSet(701))

        engine.player.cargo[0] = nil
        XCTAssertEqual(board(engine, world), .missionShip)
        XCTAssertTrue(engine.player.isBitSet(701))
        XCTAssertEqual(engine.player.cargo[16], 40)
    }
}
