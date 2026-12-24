import XCTest
import NovaSwiftKit
@testable import NovaSwiftStory

final class MissionFidelityTests: XCTestCase {

    // MARK: - Local resource builders

    /// Default outfits at @78/@86.
    private func shipWithDefaults(id: Int, cargo: Int, defaults: [(id: Int, count: Int)]) -> Resource {
        var b = [UInt8](repeating: 0, count: 1000)
        Bytes.i16(&b, 0, cargo)
        for (i, d) in defaults.prefix(4).enumerated() {
            Bytes.i16(&b, 78 + i * 2, d.id)
            Bytes.i16(&b, 86 + i * 2, d.count)
        }
        return Resource(type: NovaType.ship, id: id, name: "Ship \(id)", data: Data(b))
    }

    /// Flags at @12.
    private func outfit(id: Int, flags: Int = 0) -> Resource {
        var b = [UInt8](repeating: 0, count: 1020)
        Bytes.i16(&b, 12, flags)
        return Resource(type: NovaType.outfit, id: id, name: "Outfit \(id)", data: Data(b))
    }

    /// Classes @24, allies @32; -1 = unused.
    private func govt(id: Int, classes: [Int] = [], allies: [Int] = [], enemies: [Int] = []) -> Resource {
        var b = [UInt8](repeating: 0, count: 176)
        for i in 0..<4 { Bytes.i16(&b, 24 + i * 2, i < classes.count ? classes[i] : -1) }
        for i in 0..<4 { Bytes.i16(&b, 32 + i * 2, i < allies.count ? allies[i] : -1) }
        for i in 0..<4 { Bytes.i16(&b, 40 + i * 2, i < enemies.count ? enemies[i] : -1) }
        return Resource(type: NovaType.govt, id: id, name: "Govt \(id)", data: Data(b))
    }

    private var ownedSystems: [Resource] {
        [ownedSystemResource(id: 128, govt: 128), ownedSystemResource(id: 129, govt: 200),
         ownedSystemResource(id: 130, govt: 201), ownedSystemResource(id: 131, govt: -1)]
    }

    /// OnDestroy @582, OnRegen @837.
    private func spobWithHooks(id: Int, onDestroy: String = "", onRegen: String = "",
                               deadTime: Int = -1) -> Resource {
        var b = [UInt8](repeating: 0, count: 1100)
        Bytes.i16(&b, 578, deadTime)
        Bytes.cstr(&b, 582, onDestroy)
        Bytes.cstr(&b, 837, onRegen)
        return Resource(type: NovaType.spob, id: id, name: "Spob \(id)", data: Data(b))
    }

    /// `visibility` at @150.
    private func systWithVisibility(id: Int, visibility: String) -> Resource {
        var b = [UInt8](repeating: 0, count: 500)
        Bytes.cstr(&b, 150, visibility)
        return Resource(type: NovaType.syst, id: id, name: "Sys \(id)", data: Data(b))
    }

    private func engine(_ resources: [Resource],
                        player: PlayerState = PlayerState(shipType: 128, currentSystem: 128),
                        seed: UInt64 = 1) -> (StoryEngine, LoggingGameServices) {
        let game = makeGame(resources + [shipResource(id: 128, cargo: 100)])
        let svc = LoggingGameServices()
        let eng = StoryEngine(game: game, player: player, services: svc, seed: seed)
        return (eng, svc)
    }

    private func acceptAndComplete(_ eng: StoryEngine, _ id: Int) {
        XCTAssertTrue(eng.accept(id))
        eng.completeMission(id)
    }

    // MARK: - 1. PayVal full range

    func testPayValPositiveCreditsPaidOnceOnCompletion() {
        let (eng, _) = engine([MissionSpec(id: 200, pay: 500).resource()])
        eng.player.credits = 1000
        acceptAndComplete(eng, 200)
        XCTAssertEqual(eng.player.credits, 1500, "positive pay adds credits once, on completion")
    }

    func testPayValZeroAndMinusOneNoPay() {
        for code in [0, -1] {
            let (eng, _) = engine([MissionSpec(id: 200, pay: code).resource()])
            eng.player.credits = 1000
            acceptAndComplete(eng, 200)
            XCTAssertEqual(eng.player.credits, 1000, "pay \(code) means no pay")
        }
    }

    func testPayValUncodedNegativeDoesNothing() {
        // MS-09: -9999...0 and below -40099 do nothing.
        for code in [-500, -9999, -40100, -45000] {
            let (eng, _) = engine([MissionSpec(id: 200, pay: code).resource()])
            eng.player.credits = 1000
            acceptAndComplete(eng, 200)
            XCTAssertEqual(eng.player.credits, 1000, "pay \(code)")
        }
    }

    func testPayValCleanRecordWithGovt() {
        let (eng, _) = engine([MissionSpec(id: 200, pay: -10128).resource(),
                               govt(id: 128), govt(id: 200)] + ownedSystems)
        eng.player.systemReputation = [128: -50, 129: -30]
        acceptAndComplete(eng, 200)
        XCTAssertEqual(eng.player.reputation(atSystem: 128), 0, "govt 128's system cleaned")
        XCTAssertEqual(eng.player.reputation(atSystem: 129), -30, "other govts' systems untouched")
    }

    /// 0x00440750.
    func testPayValCleanRecordKeepsAGoodRecord() {
        let (eng, _) = engine([MissionSpec(id: 200, pay: -10128).resource(), govt(id: 128)] + ownedSystems)
        eng.player.systemReputation = [128: 40]
        acceptAndComplete(eng, 200)
        XCTAssertEqual(eng.player.reputation(atSystem: 128), 40)
    }

    func testPayValCleanRecordWithGovtAndAllies() {
        let resources = [
            MissionSpec(id: 300, pay: -20128).resource(),
            govt(id: 128, classes: [1], allies: [5]),
            govt(id: 200, classes: [5]),
            govt(id: 201, classes: [9]),
        ]
        let (eng, _) = engine(resources + ownedSystems)
        eng.player.systemReputation = [128: -50, 129: -40, 130: -30]
        acceptAndComplete(eng, 300)
        XCTAssertEqual(eng.player.reputation(atSystem: 128), 0, "named govt's system cleaned")
        XCTAssertEqual(eng.player.reputation(atSystem: 129), 0, "ally's system cleaned")
        XCTAssertEqual(eng.player.reputation(atSystem: 130), -30, "non-ally untouched")
    }

    func testPayValCleanRecordWithGovtAndClassmates() {
        let resources = [
            MissionSpec(id: 300, pay: -30128).resource(),
            govt(id: 128, classes: [7]),
            govt(id: 200, classes: [7]),
            govt(id: 201, classes: [3]),
        ]
        let (eng, _) = engine(resources + ownedSystems)
        eng.player.systemReputation = [128: -50, 129: -40, 130: -30]
        acceptAndComplete(eng, 300)
        XCTAssertEqual(eng.player.reputation(atSystem: 128), 0)
        XCTAssertEqual(eng.player.reputation(atSystem: 129), 0, "classmate's system cleaned")
        XCTAssertEqual(eng.player.reputation(atSystem: 130), -30, "non-classmate untouched")
    }

    func testPayValPercentOfCash() {
        let (eng, _) = engine([MissionSpec(id: 200, pay: -40010).resource()])
        eng.player.credits = 1000
        acceptAndComplete(eng, 200)
        XCTAssertEqual(eng.player.credits, 900)
    }

    func testPayValUpFrontFeeChargedAtAcceptNotAgainAtCompletion() {
        let (eng, _) = engine([MissionSpec(id: 200, pay: -50100).resource()])
        eng.player.credits = 1000
        XCTAssertTrue(eng.accept(200))
        XCTAssertEqual(eng.player.credits, 900, "fee deducted up-front, at accept")
        eng.completeMission(200)
        XCTAssertEqual(eng.player.credits, 900, "fee NOT charged again on completion")
    }

    func testPayValUpFrontFeeZeroBoundary() {
        let (eng, _) = engine([MissionSpec(id: 200, pay: -50000).resource()])
        eng.player.credits = 1000
        XCTAssertTrue(eng.accept(200))
        XCTAssertEqual(eng.player.credits, 1000)
    }

    // MARK: - 2. CompReward reputation reversals

    /// 0x00440410.
    func testCompRewardFullOnSuccess() {
        let resources = [MissionSpec(id: 200, compRewardGovt: 128, compLegalReward: 11).resource(),
                         govt(id: 128, classes: [1], allies: [5], enemies: [9]),
                         govt(id: 200, classes: [5]), govt(id: 201, classes: [9])] + ownedSystems
        let (eng, _) = engine(resources)
        acceptAndComplete(eng, 200)
        XCTAssertEqual(eng.player.reputation(atSystem: 128), 11)
        XCTAssertEqual(eng.player.reputation(atSystem: 129), 5, "ally +trunc(11/2)")
        XCTAssertEqual(eng.player.reputation(atSystem: 130), -5, "enemy −trunc(11/2)")
        XCTAssertEqual(eng.player.reputation(atSystem: 131), 0, "independent unchanged")
    }

    func testCompRewardHalfPenaltyOnFailure() {
        // MS-07.
        let (eng, _) = engine([MissionSpec(id: 200, returnStellar: 300,
                                           compRewardGovt: 128, compLegalReward: 10, canAbort: false).resource(),
                               govt(id: 128)] + ownedSystems)
        XCTAssertTrue(eng.accept(200))
        eng.failMission(200)
        XCTAssertEqual(eng.player.reputation(atSystem: 128), 0)
        XCTAssertTrue(eng.player.activeMission(200)?.isFailed ?? false)
        eng.playerLanded(onSpob: 300)
        XCTAssertEqual(eng.player.reputation(atSystem: 128), -5, "fail decreases record by 1/2 the reward")
        XCTAssertEqual(eng.player.reputation(atSystem: 129), 0, "only CompGovt's systems")
        XCTAssertFalse(eng.player.isMissionActive(200))
    }

    func testCompRewardFiveXPenaltyOnAbortWhenFlagSet() {
        let m = MissionSpec(id: 200, compRewardGovt: 128, compLegalReward: 10, flags1: 0x0040).resource()
        let (eng, _) = engine([m, govt(id: 128)] + ownedSystems)
        XCTAssertTrue(eng.accept(200))
        eng.abortMission(200)
        XCTAssertEqual(eng.player.reputation(atSystem: 128), -50, "abort penalty flag → -5x the reward")
    }

    func testCompRewardNoAbortPenaltyWithoutFlag() {
        let m = MissionSpec(id: 200, compRewardGovt: 128, compLegalReward: 10).resource()
        let (eng, _) = engine([m, govt(id: 128)] + ownedSystems)
        XCTAssertTrue(eng.accept(200))
        eng.abortMission(200)
        XCTAssertEqual(eng.player.reputation(atSystem: 128), 0, "no abort-penalty flag → no reputation hit")
    }

    // MARK: - 3. C / E / H ship-change outfit semantics

    private func shipChangeGame() -> StoryEngine {
        let resources = [
            shipWithDefaults(id: 300, cargo: 100, defaults: [(id: 500, count: 1)]),
            outfit(id: 400),                 // ordinary (non-persistent)
            outfit(id: 500),                 // the new hull's default
            outfit(id: 600, flags: 0x0020),  // Bible 0x0020: persists across a mission ship change
            outfit(id: 700, flags: 0x0008),  // can't-sell — NOT mission-change persistence
        ]
        let (eng, _) = engine(resources)
        return eng
    }

    func testChangeShipC_KeepsOutfitsAddsNoDefaults() {
        let eng = shipChangeGame()
        eng.player.outfits = [400: 1]
        eng.apply(set: "C300")
        XCTAssertEqual(eng.player.shipType, 300)
        XCTAssertEqual(eng.player.outfits[400], 1, "kept existing outfit")
        XCTAssertNil(eng.player.outfits[500], "C adds none of the hull's defaults")
    }

    func testChangeShipE_KeepsOutfitsAddsDefaults() {
        let eng = shipChangeGame()
        eng.player.outfits = [400: 1]
        eng.apply(set: "E300")
        XCTAssertEqual(eng.player.shipType, 300)
        XCTAssertEqual(eng.player.outfits[400], 1, "kept existing outfit")
        XCTAssertEqual(eng.player.outfits[500], 1, "E adds the hull's default outfits")
    }

    func testChangeShipH_DropsNonPersistentKeepsPersistentAddsDefaults() {
        let eng = shipChangeGame()
        eng.player.outfits = [400: 1, 600: 1, 700: 1]
        eng.apply(set: "H300")
        XCTAssertEqual(eng.player.shipType, 300)
        XCTAssertNil(eng.player.outfits[400], "H drops non-persistent outfit")
        XCTAssertEqual(eng.player.outfits[600], 1, "H keeps 0x0020 mission-change-persistent outfit")
        XCTAssertNil(eng.player.outfits[700], "can't-sell (0x0008) is not mission-change persistence")
        XCTAssertEqual(eng.player.outfits[500], 1, "H adds the hull's default outfits")
    }

    // MARK: - 4. Randomised cargo (CargoQty <= -2, CargoType == 1000)

    func testCargoQtyRandomIsWithinFiftyPercentBandAndDeterministic() {
        func run() -> (qty: Int, afterAccept: Int, afterAbort: Int) {
            let spec = MissionSpec(id: 200, cargoType: 0, cargoQty: -10, cargoPickup: 0).resource()
            let (eng, _) = engine([spec], seed: 42)
            XCTAssertTrue(eng.accept(200))
            let resolved = eng.player.activeMission(200)!.resolvedCargoQty!
            let afterAccept = eng.player.cargo[0] ?? 0
            eng.abortMission(200)
            return (resolved, afterAccept, eng.player.cargo[0] ?? 0)
        }
        let a = run(), b = run()
        XCTAssertEqual(a.qty, b.qty, "same seed → same resolved quantity")
        XCTAssertTrue((5...15).contains(a.qty), "abs(10) ± 50% is in [5,15], got \(a.qty)")
        XCTAssertEqual(a.afterAccept, a.qty, "pickup adds the resolved quantity")
        XCTAssertEqual(a.afterAbort, 0, "release removes exactly the resolved quantity")
    }

    func testCargoTypeRandomStandardIsZeroToFive() {
        let spec = MissionSpec(id: 200, cargoType: 1000, cargoQty: 4, cargoPickup: 0).resource()
        let (eng, _) = engine([spec], seed: 7)
        XCTAssertTrue(eng.accept(200))
        let type = eng.player.activeMission(200)!.resolvedCargoType!
        XCTAssertTrue((0...5).contains(type), "CargoType 1000 resolves to a standard type 0–5, got \(type)")
        XCTAssertEqual(eng.player.cargo[type], 4, "cargo added under the resolved type")
    }

    // MARK: - 5. destroyedStellars persistence

    func testDestroyStellarMarksAndRegeneratesPlayerState() {
        let (eng, _) = engine([])
        eng.apply(set: "Y128")
        XCTAssertTrue(eng.player.isStellarDestroyed(128))
        eng.apply(set: "U128")
        XCTAssertFalse(eng.player.isStellarDestroyed(128))
    }

    func testDestroyedStellarsSurvivesCodableRoundTrip() throws {
        let (eng, _) = engine([])
        eng.apply(set: "Y128 Y200")
        let data = try JSONEncoder().encode(eng.player)
        let decoded = try JSONDecoder().decode(PlayerState.self, from: data)
        XCTAssertTrue(decoded.isStellarDestroyed(128))
        XCTAssertTrue(decoded.isStellarDestroyed(200))
    }

    func testLegacyPlayerWithoutDestroyedStellarsDecodes() throws {
        var player = PlayerState(shipType: 128, currentSystem: 128)
        player.destroyedStellars = nil
        let data = try JSONEncoder().encode(player)
        let decoded = try JSONDecoder().decode(PlayerState.self, from: data)
        XCTAssertFalse(decoded.isStellarDestroyed(1), "missing field decodes as 'none destroyed'")
    }

    // MARK: - 6. Cron iterative re-evaluation flags

    private func grantCron(id: Int, flags: Int, enableOn: String, onStart: String = "G500") -> Resource {
        CronSpec(id: id, random: 100, duration: 0, flags: flags, enableOn: enableOn, onStart: onStart).resource()
    }

    func testCronNonLoopingRunsOnStartOnce() {
        let (eng, _) = engine([grantCron(id: 128, flags: 0, enableOn: "")])
        eng.advanceOneDay()
        XCTAssertEqual(eng.player.outfits[500], 1, "a normal cron runs OnStart exactly once")
    }

    func testCronLoopStartHitsCapWhenEnableStaysTrue() {
        // Cap is 0x2711 passes.
        let (eng, _) = engine([grantCron(id: 128, flags: 0x0001, enableOn: "")])
        eng.advanceOneDay()
        XCTAssertEqual(eng.player.outfits[500], 0x2711, "iterative cron re-runs OnStart up to the cap")
    }

    func testIterativeCronChecksEnableOnBeforeTheFirstRun() {
        // MS-14: Require + EnableOn are tested before every run.
        let c = CronSpec(id: 128, random: 100, duration: 0, flags: 0x0002, enableOn: "!b998",
                         onStart: "b998", onEnd: "G500").resource()
        let (eng, _) = engine([c])
        eng.advanceOneDay()
        XCTAssertNil(eng.player.outfits[500], "OnEnd's loop never runs: EnableOn is false")
    }

    func testCronLoopStartTerminatesWhenOnStartFalsifiesEnable() {
        let (eng, _) = engine([grantCron(id: 128, flags: 0x0001, enableOn: "!b999", onStart: "G500 b999")])
        eng.advanceOneDay()
        XCTAssertEqual(eng.player.outfits[500], 1, "iterative loop stops once EnableOn goes false")
        XCTAssertTrue(eng.player.isBitSet(999))
    }

    func testCronDateFieldsTreatMinusOneAsWildcard() {
        // Bible: 0 or -1 wildcards a date field.
        let spec = CronSpec(id: 128, firstDay: -1, firstMonth: -1, firstYear: -1,
                            lastDay: -1, lastMonth: -1, lastYear: -1,
                            random: 100, onStart: "G500")
        let (eng, _) = engine([spec.resource()])
        eng.advanceOneDay()
        XCTAssertEqual(eng.player.outfits[500], 1, "-1 date fields wildcard the window; the cron still fires")
    }

    // MARK: - 7. Stellar OnDestroy / OnRegen hooks

    func testYAndUDoNotRunTheStellarsOwnScripts() {
        // MS-18.
        let (eng, _) = engine([spobWithHooks(id: 400, onDestroy: "b555", onRegen: "b666")])
        eng.apply(set: "Y400")
        XCTAssertTrue(eng.player.isStellarDestroyed(400))
        XCTAssertFalse(eng.player.isBitSet(555), "Y does not run OnDestroy")
        eng.apply(set: "U400")
        XCTAssertFalse(eng.player.isStellarDestroyed(400))
        XCTAssertFalse(eng.player.isBitSet(666), "U does not run OnRegen")
    }

    func testStellarDestroyedByYRegeneratesAfterDeadTimeAndRunsOnRegen() {
        let (eng, _) = engine([spobWithHooks(id: 400, onRegen: "b666", deadTime: 3)])
        eng.apply(set: "Y400")
        eng.advanceDays(2)
        XCTAssertTrue(eng.player.isStellarDestroyed(400))
        eng.advanceDays(1)
        XCTAssertFalse(eng.player.isStellarDestroyed(400), "back after DeadTime days")
        XCTAssertTrue(eng.player.isBitSet(666), "its OnRegen runs on the way back")
    }

    // MARK: - 8. System visibility

    func testSystemVisibilityGatedByControlBit() {
        let (eng, _) = engine([systWithVisibility(id: 900, visibility: "b500")])
        XCTAssertFalse(eng.isSystemVisible(900), "hidden while gate bit is clear")
        XCTAssertEqual(eng.hiddenSystemIDs(), [900])

        eng.apply(set: "b500")
        XCTAssertTrue(eng.isSystemVisible(900), "visible once gate bit is set")
        XCTAssertTrue(eng.hiddenSystemIDs().isEmpty)
    }

    func testSystemWithoutVisibilityTestIsAlwaysVisible() {
        let (eng, _) = engine([systWithVisibility(id: 900, visibility: "")])
        XCTAssertTrue(eng.isSystemVisible(900), "blank visibility test → always visible")
        XCTAssertTrue(eng.hiddenSystemIDs().isEmpty)
    }

    func testUnknownSystemIsVisible() {
        let (eng, _) = engine([])
        XCTAssertTrue(eng.isSystemVisible(12345), "unknown system id is not hidden")
    }
}
