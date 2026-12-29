import XCTest
import NovaSwiftKit
import NovaSwiftEngine
@testable import NovaSwiftStory

/// Loads every plug-in under data/plugins over the stock data, decodes everything it ships and flies in it.
final class LocalPluginSweepTests: XCTestCase {
    private struct Clean: NCBTestContext {
        func isBitSet(_ n: Int) -> Bool { false }
        func hasOutfit(_ id: Int) -> Bool { false }
        func isSystemExplored(_ id: Int) -> Bool { false }
        var playerIsMale: Bool { true }
        var unregisteredDays: Int { 0 }
    }

    private static let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func sweep(_ shard: Int, of shards: Int) throws {
        let base = GameLibrary.discoverResourceFiles(in: Self.repo.appendingPathComponent("data/base"))
        let found = GameLibrary.discoverPlugins(in: Self.repo.appendingPathComponent("data/plugins"))
        guard !base.isEmpty, !found.isEmpty else { throw XCTSkip("No stock data or plug-ins under data/") }
        for i in found.indices where i % shards == shard {
            var bundles = found
            for j in bundles.indices { bundles[j].isEnabled = j == i }
            let sink = PluginLoadFailureSink()
            let all = try GameLibrary.merge(baseFiles: base, plugins: bundles, failures: sink)
            let id = found[i].id
            let mine = { (t: NovaSwiftKit.FourCharCode) in all.resources(of: t).filter { $0.pluginID == id || found[i].isTotalConversion } }
            var problems = sink.failures.map { "\($0.fileName): \($0.message)" }

            func check(_ type: NovaSwiftKit.FourCharCode, _ decode: (Data) throws -> Void) {
                for r in mine(type) {
                    autoreleasepool { do { try decode(r.data) } catch { problems.append("\(type) #\(r.id): \(error)") } }
                }
            }
            check(NovaType.rleD) { _ = try RLED.decodeMasks($0); _ = try RLED.decode($0) }
            check(NovaType.pict) { _ = try PICT.decode($0) }
            check(NovaType.cicn) { _ = try CICN.decode($0) }
            check(NovaType.snd) { _ = try SndDecoder.decode($0) }

            let game = NovaGame(all)
            for m in all.resources(of: NovaType.mission).map(MissionRes.init) {
                _ = NCBTest(m.availBits).evaluate(Clean())
                for e in [m.onAccept, m.onRefuse, m.onSuccess, m.onFailure, m.onAbort, m.onShipDone] { _ = NCBSet.parse(e) }
            }
            let galaxy = Galaxy(game: game)
            let systems = game.systems()
            var npcs = 0
            for s in systems.enumerated().filter({ $0.offset % max(1, systems.count / 25) == 0 }).map(\.element) {
                let hull = game.ships().first?.id ?? 128
                let player = try XCTUnwrap(galaxy.makeShip(hull, at: Vec2(), angle: 0), "\(id): hull \(hull)")
                let world = GameSession.makeWorld(game: game, systemID: s.id, player: player, galaxy: galaxy).world
                world.intent.thrust = true; world.intent.firePrimary = true
                for _ in 0..<240 { world.step(1.0 / 30.0) }
                npcs += world.npcs.count
                XCTAssertTrue(world.player.position.x.isFinite && world.player.position.y.isFinite, "\(id) system \(s.id)")
            }
            print("SWEEP \(id) tc=\(found[i].isTotalConversion) files=\(found[i].allFileURLs.count) resources=\(all.totalCount) systems=\(systems.count) npcs=\(npcs) problems=\(problems.count)")
            for p in problems.prefix(12) { print("SWEEP   \(id): \(p)") }
        }
    }

    /// Plug-ins put odd but well-formed values in every field; the engine must shrug them off.
    private func oddValues(seed: UInt64) throws {
        let base = GameLibrary.discoverResourceFiles(in: Self.repo.appendingPathComponent("data/base"))
        guard !base.isEmpty else { throw XCTSkip("No stock data under data/base") }
        let stock = try GameLibrary.merge(baseFiles: base)
        var x = seed
        func next(_ n: Int) -> Int { x ^= x << 13; x ^= x >> 7; x ^= x << 17; return Int(x % UInt64(n)) }
        let odd = [0, 1, -1, -2, 127, 128, 32767, -32768, 1000, 9999]
        let types = [NovaType.ship, NovaType.weapon, NovaType.outfit, NovaType.syst, NovaType.spob, NovaType.govt,
                     NovaType.dude, NovaType.fleet, NovaType.pers, NovaType.shan, NovaType.spin, NovaType.boom, NovaType.roid]
        for round in 0..<8 {
            var all = stock
            for type in types {
                for r in stock.resources(of: type) {
                    var d = [UInt8](r.data)
                    guard d.count >= 2 else { continue }
                    for _ in 0..<3 {
                        let at = next(min(d.count, 160) / 2) * 2, v = odd[next(odd.count)]
                        d[at] = UInt8(v >> 8 & 255); d[at + 1] = UInt8(v & 255)
                    }
                    all.add(Resource(type: type, id: r.id, name: r.name, data: Data(d)))
                }
            }
            let game = NovaGame(all), galaxy = Galaxy(game: game)
            let ships = game.ships(), systems = game.systems()
            for _ in 0..<6 {
                let hull = ships[next(ships.count)].id, system = systems[next(systems.count)].id
                print("ODD seed=\(seed) round=\(round) hull=\(hull) system=\(system)")
                guard let player = galaxy.makeShip(hull, at: Vec2(), angle: 0) else { continue }
                let world = GameSession.makeWorld(game: game, systemID: system, player: player, galaxy: galaxy).world
                world.intent.firePrimary = true; world.intent.fireSecondary = true
                for t in 0..<240 { world.intent.thrust = t % 90 < 45; world.intent.reverse = t % 90 > 70; world.step(1.0 / 30.0) }
                XCTAssertTrue(world.player.position.x.isFinite && world.player.velocity.x.isFinite, "hull \(hull) system \(system)")
                for n in world.npcs { XCTAssertTrue(n.position.x.isFinite, "NPC hull \(n.shipTypeID)") }
            }
        }
    }

    func testOddValuesA() throws { try oddValues(seed: 0x5EED) }
    func testOddValuesB() throws { try oddValues(seed: 0xC0FFEE) }
    func testOddValuesC() throws { try oddValues(seed: 0xBAD5EED) }

    func testSweep0() throws { try sweep(0, of: 4) }
    func testSweep1() throws { try sweep(1, of: 4) }
    func testSweep2() throws { try sweep(2, of: 4) }
    func testSweep3() throws { try sweep(3, of: 4) }
}
