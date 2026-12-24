import XCTest
@testable import NovaSwiftEngine

/// FL-12 / UI-08: square envelope, 0.75 px/tick per axis.
final class PlayerLandingTests: XCTestCase {

    func testEnvelopeAndSpeedMatchTheOriginal() {
        // R = round(96 × 1.75) = 168.
        XCTAssertEqual(PlayerLanding.reach(radius: 48), 168)
        XCTAssertTrue(PlayerLanding.inEnvelope(offset: Vec2(160, 160), radius: 48))
        XCTAssertFalse(PlayerLanding.inEnvelope(offset: Vec2(0, 168), radius: 48))
        XCTAssertEqual(PlayerLanding.perAxisSpeedLimit, 22.5, accuracy: 1e-9)
        XCTAssertTrue(PlayerLanding.isSlowEnough(Vec2(22.5, -22.5)))
        XCTAssertFalse(PlayerLanding.isSlowEnough(Vec2(0, 23)))
        XCTAssertTrue(PlayerLanding.isSlowEnough(Vec2()), "parked after takeoff")
    }

    func testParkedShipBeforeClearanceIsAskedToRequestNotToSlowDown() {
        XCTAssertEqual(PlayerLanding.prompt(canLandNow: false, slowEnough: true, needsRequest: true, cloaked: false),
                       .request)
        XCTAssertEqual(PlayerLanding.prompt(canLandNow: true, slowEnough: true, needsRequest: false, cloaked: false),
                       .land)
        XCTAssertEqual(PlayerLanding.prompt(canLandNow: false, slowEnough: false, needsRequest: true, cloaked: false),
                       .slowDown)
        XCTAssertEqual(PlayerLanding.prompt(canLandNow: false, slowEnough: false, needsRequest: false, cloaked: false),
                       .slowDown)
        XCTAssertEqual(PlayerLanding.prompt(canLandNow: false, slowEnough: true, needsRequest: false, cloaked: true),
                       .none)
    }
}
