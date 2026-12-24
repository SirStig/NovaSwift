import Foundation
import NovaSwiftKit
import NovaSwiftEngine

/// Escort panel (E, keys 1-5, F/D/V/C/Alt-C; STR# 2002), Escorts window (DITL #1022) and roster to live-wing bookkeeping.
public final class FlightEscorts {

    public struct PanelRow: Sendable, Equatable {
        public var label: String
        public var order: String
        public var enabled: Bool
        public var selected: Bool
    }

    /// Title #133, groups #140-#144, orders #145-#149; fade 0...32.
    public struct PanelDisplay: Sendable, Equatable {
        public var title: String
        public var rows: [PanelRow]
        public var level: Int
    }

    public struct Member: Sendable, Equatable {
        public var entityID: Int
        public var recordID: Int?
        public var name: String
        public var shipTypeID: Int
        public var shieldFraction: Double
        public var armorFraction: Double
        public var isFighter: Bool
        public var disabled: Bool
        public var originLabel: String
        /// Not bay fighters.
        public var canRelease: Bool
    }

    public private(set) var panel = EscortCommandPanel()
    private var clock: Double = 0          // seconds of flight
    private var rawCalls = 0.0

    public init() {}

    private var tickCount60: Double { clock * 60 }

    /// Entity ids restart with each `World`; carried escorts survive for `respawn`.
    public func reset() {
        panel = EscortCommandPanel()
        clock = 0
        rawCalls = 0
        recordByEntity = [:]
        droppedRecords = []
    }


    public enum PressE: Equatable, Sendable { case opened, noEscorts(String), closed }

    /// snd 150, or #51 and snd 153 when there are none.
    public func pressE(world: World, game: NovaGame) -> PressE {
        switch panel.pressE(hasEscorts: world.playerEscortRoster().any, now: tickCount60) {
        case .opened: return .opened
        case .noEscorts: return .noEscorts(game.stringList(2002)?.string(at: 51) ?? "")
        case .closed: return .closed
        }
    }

    /// 0...4 = keys 1...5.
    public func pressGroupKey(_ k: Int, world: World) -> (consumed: Bool, picked: Bool) {
        guard panel.isOpen else { return (false, false) }
        let roster = world.playerEscortRoster()
        let picked = panel.pressGroupKey(k, hasCategory: { roster.perCategory[$0] > 0 }, now: tickCount60)
        return (true, picked)
    }

    /// Goes to the selected group while the panel is up, else all escorts.
    @discardableResult
    public func order(_ code: Int, world: World) -> String? {
        let category = panel.order(code)
        let text = world.originalAI.commandPlayerEscortGroup(category: category, command: code, world: world)
        world.lastEscortOrderChanged = text != nil
        if world.lastEscortOrderChanged { panel.orderTaken(now: tickCount60) }
        return text
    }

    @discardableResult
    public func orderGroup(category: Int?, command: Int, world: World) -> String? {
        let text = world.originalAI.commandPlayerEscortGroup(category: category, command: command, world: world)
        world.lastEscortOrderChanged = text != nil
        return text
    }

    /// #144, #140-#149; indexed by `OriginalEscortCommand`.
    public static func windowLabels(game: NovaGame) -> (title: String, groups: [String], orders: [Int: String]) {
        let list = game.stringList(2002)
        func s(_ i: Int) -> String { list?.string(at: i) ?? "" }
        return (s(133), [s(144), s(140), s(141), s(142), s(143)],
                [OriginalEscortCommand.defend: s(145), OriginalEscortCommand.attack: s(146),
                 OriginalEscortCommand.hold: s(147), OriginalEscortCommand.returnToHangar: s(148),
                 OriginalEscortCommand.formation: s(149)])
    }

    public func tick(dt: Double, world: World) {
        clock += dt
        rawCalls += dt * OriginalClock.rawCallsPerSecond
        let frames = Int(rawCalls)
        rawCalls -= Double(frames)
        let roster = world.playerEscortRoster()
        panel.tick(frames: frames, now: tickCount60, liveEscorts: roster.live,
                   fighterOut: { roster.fighterOut[$0] })
    }

    public func display(world: World, game: NovaGame) -> PanelDisplay? {
        guard panel.isOpen else { return nil }
        let roster = world.playerEscortRoster()
        let list = game.stringList(2002)
        func s(_ i: Int) -> String { list?.string(at: i) ?? "" }
        func orderText(_ o: Int) -> String {
            switch o {
            case 1: return s(145)
            case 2: return s(146)
            case 3: return s(148)
            case 4: return s(147)
            default: return s(149)
            }
        }
        var rows = [PanelRow(label: s(144), order: "", enabled: roster.any, selected: panel.group == -1)]
        for c in 0..<4 {
            let live = roster.perCategory[c] > 0
            rows.append(PanelRow(label: s(140 + c), order: live ? orderText(panel.orders[c]) : "",
                                 enabled: live, selected: panel.group == c))
        }
        return PanelDisplay(title: s(133), rows: rows, level: panel.level)
    }


    public func members(world: World, pilot: PlayerState) -> [Member] {
        world.playerEscorts.map { s in
            let rec = s.escortRecordID.flatMap { pilot.escort(id: $0) }
            var origin = ""
            if let rec { origin = rec.origin == .hired ? "Hired · \(rec.dailyFee)cr/day" : "Captured" }
            return Member(entityID: s.entityID, recordID: s.escortRecordID, name: s.name,
                          shipTypeID: s.shipTypeID, shieldFraction: s.shieldFraction,
                          armorFraction: s.armorFraction, isFighter: s.carrierID != nil,
                          disabled: s.disabled, originLabel: origin,
                          canRelease: rec != nil && s.carrierID == nil)
        }
    }

    /// 0x004853a0: takes its cargo share, leaves the roster and stays as an ordinary NPC.
    public static func release(recordID: Int, world: World, game: NovaGame, pilot: inout PlayerState) {
        if let rec = pilot.escort(id: recordID) {
            let missionCargo = StoryEngine(game: game, player: pilot).carriedMissionCargo()
            _ = PilotEconomy.transferCargoToEscort(&pilot, recipientHolds: game.ship(rec.shipType)?.cargoSpace ?? 0,
                                                   missionCargo: missionCargo, galaxy: Galaxy(game: game))
        }
        _ = pilot.removeEscort(id: recordID)
        for ship in world.playerEscorts where ship.escortRecordID == recordID {
            ship.escortRecordID = nil
            let inherent = game.ship(ship.shipTypeID)?.inherentAI ?? 0
            world.releaseFromPlayerCommand(ship, aiType: AIType(raw: inherent))
        }
    }


    private var recordByEntity: [Int: Int] = [:]
    private var droppedRecords: Set<Int> = []

    /// Jump carries state without refilling (0x0041af90).
    private struct Carried {
        var shield: Double, armor: Double, fuel: Double
        var ammo: [Int]
        var docked: [Int]
    }
    private var carried: [Int: Carried] = [:]

    public enum Arrival: Equatable, Sendable {
        case populate
        case jump
        case gate(Int)
    }
    private var arrival: Arrival = .populate

    /// Call before each tick so a destroyed or disabled ship can still be struck from the roster.
    public func track(world: World) {
        for s in world.playerEscorts { if let rid = s.escortRecordID { recordByEntity[s.entityID] = rid } }
    }

    /// A non-mission freighter (InherentAI < 3) takes its share.
    @discardableResult
    private func transferCargo(recordID: Int, game: NovaGame, pilot: inout PlayerState) -> [Int: Int] {
        guard let rec = pilot.escort(id: recordID), rec.missionID == nil,
              let hull = game.ship(rec.shipType), hull.inherentAI < 3 else { return [:] }
        let missionCargo = StoryEngine(game: game, player: pilot).carriedMissionCargo()
        return PilotEconomy.transferCargoToEscort(&pilot, recipientHolds: hull.cargoSpace,
                                                  missionCargo: missionCargo, galaxy: Galaxy(game: game))
    }

    public func note(event: WorldEvent, pilot: inout PlayerState, world: World? = nil,
                     game: NovaGame? = nil) -> String? {
        switch event {
        case let .escortLeftWingDisabled(entityID, freighter):
            // A disabled escort leaves the wing; a freighter takes its cargo share until repaired or lost.
            guard let rid = recordByEntity[entityID] else { return nil }
            droppedRecords.insert(rid)
            if freighter, let game {
                let moved = transferCargo(recordID: rid, game: game, pilot: &pilot)
                world?.ship(id: entityID)?.cargo = moved
            }
            return nil
        case .escortRejoined(let entityID, _):
            if let rid = recordByEntity[entityID] { droppedRecords.remove(rid) }
            return nil
        case let .fighterRecoveredToBay(entityID, _):
            guard let rid = recordByEntity[entityID] else { return nil }
            recordByEntity[entityID] = nil
            droppedRecords.remove(rid)
            _ = pilot.removeEscort(id: rid)
            return nil
        case let .shipCapturedByNPC(entityID, _, _):
            // A boarder took one of the escorts.
            guard let rid = recordByEntity[entityID] else { return nil }
            recordByEntity[entityID] = nil
            if droppedRecords.remove(rid) != nil { _ = pilot.removeEscort(id: rid); return nil }
            return lose(recordID: rid, game: game, pilot: &pilot)
        case let .shipDestroyed(entityID, _, _):
            guard let rid = recordByEntity[entityID] else { return nil }
            recordByEntity[entityID] = nil
            if droppedRecords.remove(rid) != nil {
                _ = pilot.removeEscort(id: rid)
                return nil   // the original prints no line when an escort dies (UI-11)
            }
            return lose(recordID: rid, game: game, pilot: &pilot)
        default:
            return nil
        }
    }

    private func lose(recordID: Int, game: NovaGame?, pilot: inout PlayerState) -> String? {
        if let game { transferCargo(recordID: recordID, game: game, pilot: &pilot) }
        _ = pilot.removeEscort(id: recordID)
        return nil   // no status line for a lost escort in the original (UI-11)
    }

    /// Unrepaired dropped escorts stay behind, disabled ones are lost, the rest keep shields, armor, fuel and ammo. Call `respawn` on the new world.
    public func carryThroughJump(world: World, pilot: inout PlayerState, game: NovaGame?,
                                 via next: Arrival) -> [String] {
        carried = [:]
        var lines: [String] = []
        for ship in world.npcs {
            guard let rid = recordByEntity[ship.entityID], droppedRecords.contains(rid) else { continue }
            recordByEntity[ship.entityID] = nil
            droppedRecords.remove(rid)
            _ = pilot.removeEscort(id: rid)
        }
        for ship in world.npcs where ship.isAlive && ship.brain?.leaderID == World.playerEntityID {
            guard let rid = recordByEntity[ship.entityID] else { continue }
            if ship.disabled {
                recordByEntity[ship.entityID] = nil
                if let line = lose(recordID: rid, game: game, pilot: &pilot) { lines.append(line) }
                continue
            }
            carried[rid] = Carried(shield: ship.shield, armor: ship.armor, fuel: ship.fuel,
                                   ammo: ship.weapons.map(\.ammo), docked: ship.fighterBays.map(\.docked))
        }
        arrival = next
        return lines
    }

    /// Idempotent by record. Launch: formation slot, 50-100 px at random bearing (0x00422400). Jump: ~892 px behind slot, damage kept. Gate: out of the gate after a short hold.
    public func respawn(world: World, pilot: PlayerState) {
        guard let galaxy = world.galaxy else { return }
        let live = Set(world.playerEscorts.compactMap { $0.escortRecordID })
        for rec in pilot.escortWing where !live.contains(rec.id) {
            let player = world.player
            let slot = world.playerEscorts.count
            let heading = AIBrain.wingHeading(for: player)
            guard let ship = galaxy.makeLoadedShip(rec.shipType, government: independentGovt,
                                                   at: player.position, angle: heading,
                                                   skillScale: galaxy.skillVarianceScale(classOf: nil, rng: &world.rng))
            else { continue }
            ship.position = AIBrain.formationStation(leaderPosition: player.position, leaderRadius: player.radius,
                                                     heading: heading, slot: slot, escortRadius: ship.radius)
            ship.angle = heading
            ship.velocity = player.velocity
            if arrival != .populate {
                ship.angle = player.angle
                if case .gate = arrival {} else {
                    ship.position += Vec2.heading(ship.angle + .pi) * OriginalSpawnRules.escortJumpLag
                }
                if let c = carried[rec.id] {
                    ship.shield = min(ship.maxShield, c.shield)
                    ship.armor = min(ship.maxArmor, c.armor)
                    ship.fuel = min(ship.maxFuel, c.fuel)
                    if c.ammo.count == ship.weapons.count {
                        for (mount, ammo) in zip(ship.weapons, c.ammo) { mount.ammo = ammo }
                    }
                    if c.docked.count == ship.fighterBays.count {
                        for (bay, docked) in zip(ship.fighterBays, c.docked) { bay.docked = docked }
                    }
                }
                if case let .gate(gateID) = arrival {
                    _ = world.addEscortEmergingWithPlayer(ship, gateID: gateID)
                } else {
                    world.addNPC(ship, arrival: .hyperspace)
                }
            } else {
                let bearing = Double(world.rng.range(360)) * .pi / 180
                let dist = Double(world.rng.range(50) + 50)
                ship.position = player.position + Vec2.heading(bearing) * dist
                ship.angle = player.angle
                world.addNPC(ship, arrival: .populate)
            }
            world.recruitEscort(ship)
            ship.escortRecordID = rec.id
            recordByEntity[ship.entityID] = rec.id
        }
        arrival = .populate
        carried = [:]
    }

    public static func respawnRoster(world: World, pilot: PlayerState) {
        FlightEscorts().respawn(world: world, pilot: pilot)
    }
}
