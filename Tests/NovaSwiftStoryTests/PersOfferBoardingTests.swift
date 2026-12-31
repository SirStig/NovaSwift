import XCTest
import NovaSwiftKit
import NovaSwiftEngine
@testable import NovaSwiftStory

final class PersOfferBoardingTests: XCTestCase {
    private func put16(_ b: inout [UInt8], _ off: Int, _ v: Int) {
        let u = UInt16(bitPattern: Int16(v))
        b[off] = UInt8(u >> 8); b[off + 1] = UInt8(u & 0xFF)
    }

    private func makeFlight(persFlags: Int = 0x0200, linkMission: Int = 140) -> (NovaGame, World, Ship) {
        var b = [UInt8](repeating: 0, count: 400)
        put16(&b, 2, -1); put16(&b, 10, 134)
        put16(&b, 44, -1); put16(&b, 46, -1); put16(&b, 48, linkMission); put16(&b, 50, persFlags)
        var strings = [String](repeating: "", count: 130)
        strings[129] = "You can't board this ship."
        let game = makeGame([Resource(type: NovaType.pers, id: 131, name: "Drifting Derelict", data: Data(b)),
                             MissionSpec(id: 140, availLocation: 2, availRandom: 100).resource(),
                             shipResource(id: 128, cargo: 100), stringListResource(2002, strings)])
        let stats = ShipStats(maxSpeed: 300, acceleration: 200, turnRate: 3)
        let world = World(player: Ship(name: "Player", stats: stats))
        world.galaxy = Galaxy(game: game)
        let hulk = Ship(name: "Derelict", stats: stats, position: Vec2(50, 0))
        hulk.maxArmor = 100
        hulk.armor = 10
        hulk.disabled = true
        hulk.heldDisabled = true
        hulk.personID = 131
        hulk.brain = AIBrain(aiType: .wimpyTrader, govt: independentGovt)
        world.addNPC(hulk)
        world.step(1.0 / 30.0)
        _ = world.drainEvents()
        return (game, world, hulk)
    }

    private var pilot = PlayerState(shipType: 128, currentSystem: 128)

    func testEligibleOfferReplacesThePlunderWindow() {
        let (game, world, _) = makeFlight()
        let plunder = FlightPlunder()
        XCTAssertEqual(plunder.board(world: world, game: game, pilot: &pilot), .persOffer(personID: 131, missionID: 140))
        XCTAssertFalse(plunder.isOpen)
    }

    func testDecliningLeavesTheShipBoardable() {
        let (game, world, _) = makeFlight()
        let plunder = FlightPlunder()
        _ = plunder.board(world: world, game: game, pilot: &pilot)
        world.finishPersOffer(accepted: false)
        XCTAssertEqual(plunder.board(world: world, game: game, pilot: &pilot), .persOffer(personID: 131, missionID: 140))
    }

    func testAcceptingLatchesTheShipBoarded() {
        let (game, world, _) = makeFlight()
        let plunder = FlightPlunder()
        _ = plunder.board(world: world, game: game, pilot: &pilot)
        world.finishPersOffer(accepted: true)
        XCTAssertEqual(plunder.board(world: world, game: game, pilot: &pilot), .refused)
        XCTAssertFalse(plunder.isOpen)
    }

    func testIneligibleMissionPlunders() {
        let (game, world, _) = makeFlight(linkMission: 999)
        XCTAssertEqual(FlightPlunder().board(world: world, game: game, pilot: &pilot), .window)
    }

    func testMissionOfferedOnHailPlunders() {
        let (game, world, _) = makeFlight(persFlags: 0)
        XCTAssertEqual(FlightPlunder().board(world: world, game: game, pilot: &pilot), .window)
    }

    func testOnlyAcceptedBoardingOffersLatch() {
        let (game, world, _) = makeFlight()
        world.finishPersOffer(accepted: true)
        XCTAssertEqual(FlightPlunder().board(world: world, game: game, pilot: &pilot), .persOffer(personID: 131, missionID: 140))
    }

    private func settle(persFlags: Int, accepted: Bool) throws -> (defeated: Bool, departing: Bool) {
        let (game, world, hulk) = makeFlight(persFlags: persFlags)
        var state = pilot
        FlightPersOffer.settle(personID: 131, mission: try XCTUnwrap(game.mission(140)), accepted: accepted,
                               engine: StoryEngine(game: game, player: state), state: &state, world: world, game: game)
        return (state.defeatedPers?.contains(131) ?? false, hulk.brain?.state == .departing)
    }

    func testBoardingOfferDeactivatesEvenWhenDeclined() throws {
        XCTAssertTrue(try settle(persFlags: 0x0200 | 0x0100, accepted: false).defeated)
        XCTAssertTrue(try settle(persFlags: 0x0200 | 0x0100, accepted: true).defeated)
        XCTAssertFalse(try settle(persFlags: 0x0200, accepted: true).defeated)
    }

    func testBoardingOfferIgnoresLeaveFlag() throws {
        XCTAssertFalse(try settle(persFlags: 0x0200 | 0x0800, accepted: true).departing)
    }

    func testHailOfferAppliesFlagsOnlyOnAccept() throws {
        let declined = try settle(persFlags: 0x0900, accepted: false)
        XCTAssertFalse(declined.defeated || declined.departing)
        let accepted = try settle(persFlags: 0x0900, accepted: true)
        XCTAssertTrue(accepted.defeated && accepted.departing)
    }
}
