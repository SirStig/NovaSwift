import Foundation
import NovaSwiftKit
import NovaSwiftEngine

/// Boarding and Plunder window (DITL #1011; 0x00482940, 0x0045a3d0). The loot rolls are in `World`; this sequences them.
public final class FlightPlunder {

    public static let boardingRange: Double = 280

    public struct View: Sendable, Equatable {
        public var shipID: Int
        public var name: String
        /// Empty once looted.
        public var cargo: [(name: String, tons: Int)]
        public var credits: Int
        public var ammo: Int
        public var energy: Int
        /// Percent, nil = can't be captured.
        public var captureChance: Int?
        public var cargoTons: Int { cargo.reduce(0) { $0 + $1.tons } }

        public static func == (a: View, b: View) -> Bool {
            a.shipID == b.shipID && a.name == b.name && a.credits == b.credits && a.ammo == b.ammo
                && a.energy == b.energy && a.captureChance == b.captureChance
                && a.cargo.map(\.name) == b.cargo.map(\.name) && a.cargo.map(\.tons) == b.cargo.map(\.tons)
        }
    }

    public enum Action: Int, Sendable { case energy = 0, cargo, credits, ammo, capture }

    public enum Boarding: Equatable, Sendable {
        case nothing
        /// STR# 2002 #127-#129, snd 154.
        case recovered(String?)
        case missionShip
        /// End with `World.finishPersOffer`.
        case persOffer(personID: Int, missionID: Int)
        case refused
        case window
    }

    /// DLOG 1018.
    public struct CaptureChoice: Sendable, Equatable {
        public var shipID: Int
        public var shipTypeID: Int
        public var name: String
    }

    public struct Result: Sendable {
        public var messages: [String] = []
        public var closed = false
        /// snd 153.
        public var refused = false
        public var choice: CaptureChoice?
    }

    public private(set) var shipID: Int?
    private var panic: World.PlunderPanic?

    public init() {}

    public var isOpen: Bool { shipID != nil }


    /// Targeted disabled hulk in range, else the nearest.
    public func board(world: World, game: NovaGame, pilot: inout PlayerState) -> Boarding {
        shipID = nil
        guard world.player.isAlive else { return .nothing }
        let pos = world.player.position
        func boardable(_ s: Ship) -> Bool {
            s.isAlive && s.disabled && s !== world.player && (s.position - pos).length <= Self.boardingRange
        }
        var hulk: Ship?
        if let tid = world.player.currentTargetID, let s = world.ship(id: tid), boardable(s) {
            hulk = s
        } else if let nearest = world.npcs.filter(boardable)
            .min(by: { ($0.position - pos).length < ($1.position - pos).length }) {
            world.selectTarget(id: nearest.entityID)   // lock it so the plunder targets it
            hulk = nearest
        }
        guard let hulk else { return .nothing }
        if let mission = hulk.missionID,
           world.boardMissionShip(shipID: hulk.entityID,
                                  as: WorldPilotLink.missionBoarding(mission, pilot: pilot, game: game)) {
            return .missionShip
        }
        guard world.canBoardPers(shipID: hulk.entityID) else { return .refused }
        if let pid = hulk.personID, let mission = WorldPilotLink.persBoardingOffer(pid, pilot: pilot, game: game),
           world.boardForPersOffer(shipID: hulk.entityID) {
            return .persOffer(personID: pid, missionID: mission)
        }
        guard let manifest = world.board(shipID: hulk.entityID) else { return .nothing }
        let strs = game.stringList(2002)
        // A former escort or bay fighter is recovered, with no plunder window.
        if let recovery = world.recoverOnBoarding(shipID: hulk.entityID) {
            switch recovery {
            case let .escortRepaired(cargo):
                for (type, tons) in cargo { pilot.cargo[type, default: 0] += tons }
                return .recovered(strs?.string(at: 127))
            case .fighterRepaired: return .recovered(strs?.string(at: 128))
            case .fighterCaptured: return .recovered(strs?.string(at: 129))
            }
        }
        shipID = manifest.shipID
        panic = World.PlunderPanic(rand: { Int.random(in: 0..<$0) })
        grantLoot(manifest: manifest, world: world, game: game, pilot: &pilot)
        return .window
    }

    private func grantLoot(manifest: World.BoardingManifest, world: World, game: NovaGame, pilot: inout PlayerState) {
        let loot = world.takePlunderOutfits(from: manifest.shipID)
        guard !loot.isEmpty else { return }
        for oid in loot { pilot.grantOutfit(oid) }
        // Original hands over one outfit type per boarding (0x00482940), so the first type names the line.
        guard let first = loot.first, let outfit = game.outfit(first) else { return }
        let count = loot.filter { $0 == first }.count
        pendingMessages.append(OriginalText(game: game).retrievedOutfit(
            count: count, singular: outfit.lowercaseDisplayName, plural: outfit.lowercasePluralDisplayName))
    }

    public private(set) var pendingMessages: [String] = []
    public func drainMessages() -> [String] {
        defer { pendingMessages.removeAll() }
        return pendingMessages
    }


    public func view(world: World, game: NovaGame, pilot: PlayerState, galaxy: Galaxy) -> View? {
        guard let id = shipID, let m = world.boardingManifest(for: id) else { return nil }
        let free = PilotEconomy.freeMass(pilot, galaxy: galaxy)
        return View(shipID: id, name: m.name,
                    cargo: m.cargo.map { (Self.commodityName($0.commodity, game), $0.tons) },
                    credits: m.credits,
                    ammo: world.ammoAboard(id, freeMass: free),
                    energy: Int(world.fuelAboard(id).rounded()),
                    captureChance: m.captureChance)
    }

    public static func enabled(_ action: Action, _ v: View) -> Bool {
        switch action {
        case .energy: return v.energy > 0
        case .cargo: return v.cargoTons > 0
        case .credits: return v.credits > 0
        case .ammo: return v.ammo > 0
        case .capture: return v.captureChance != nil
        }
    }

    static func commodityName(_ id: Int, _ game: NovaGame) -> String {
        if let c = Commodity(rawValue: id) { return game.commodityName(c) }
        return "Cargo"
    }


    /// The hulk may self-destruct first (`rand(100) ≤ panic`, STR# 2002 #113).
    public func press(_ action: Action, world: World, game: NovaGame, galaxy: Galaxy,
                      pilot: inout PlayerState) -> Result {
        var r = Result()
        guard let id = shipID, let v = view(world: world, game: game, pilot: pilot, galaxy: galaxy) else {
            r.closed = true
            return r
        }
        guard Self.enabled(action, v) else { r.refused = true; return r }
        if var p = panic {
            let blows = p.rollsSelfDestruct(rand: { Int.random(in: 0..<$0) })
            panic = p
            if blows { return selfDestruct(id, world: world, game: game) }
        }
        let text = OriginalText(game: game)
        switch action {
        case .credits:
            let credits = world.takePlunderCredits(from: id)
            guard credits > 0 else { return r }
            panic?.looted(.credits)
            pilot.credits += credits
            r.messages.append(text.plunderedCredits)   // #116 #33 #108
        case .cargo:
            // Fleet shares the live ship's hold.
            pilot.cargo = world.player.cargo
            let room = PilotEconomy.cargoFree(pilot, galaxy: galaxy)
            let taken = world.takePlunderCargo(from: id, room: room)
            panic?.looted(.cargo)
            if let (commodity, tons) = taken.first {
                pilot.cargo = world.player.cargo   // the engine already loaded the ship
                let name = Commodity(rawValue: commodity).map { game.commodityName($0) } ?? ""
                r.messages.append(text.plunderedCargo(tons: tons, name: name))
            } else {
                r.messages.append(text.plunderCargoNoRoom)
            }
        case .energy:
            // #6 nothing fits, #5 tank still short, #4 full.
            let took = world.takePlunderFuel(from: id)
            guard took >= 1 else { r.messages.append(text.plunderedEnergy(tookAny: false, tankFull: false)); return r }
            panic?.looted(.fuel)
            pilot.fuel = world.player.fuel
            r.messages.append(text.plunderedEnergy(tookAny: true, tankFull: world.player.fuel >= world.player.maxFuel))
        case .ammo:
            // Ask before taking: an emptied bank no longer qualifies.
            let ammoOutfit = world.ammoPlunderOutfit(of: id)
            let rounds = world.takePlunderAmmo(from: id, freeMass: PilotEconomy.freeMass(pilot, galaxy: galaxy))
            guard rounds > 0, let ammoOutfit else { r.messages.append(text.misc(117)); return r }
            panic?.looted(.ammo)
            r.messages.append(text.plunderedAmmo(rounds: rounds, singular: ammoOutfit.lowercaseDisplayName,
                                                 plural: ammoOutfit.lowercasePluralDisplayName))
        case .capture:
            return capture(id, world: world, game: game, pilot: &pilot)
        }
        return r
    }

    /// Clears the panic; the hulk stays disabled.
    public func abort(world: World?) {
        if let id = shipID { world?.finishBoardingWithoutCapture(shipID: id) }
        shipID = nil
        panic = nil
    }

    private func selfDestruct(_ id: Int, world: World, game: NovaGame) -> Result {
        world.selfDestructHulk(id)
        shipID = nil
        panic = nil
        var r = Result()
        r.closed = true
        r.messages.append(game.stringList(2002)?.string(at: 113) ?? "The ship self-destructs!")
        return r
    }

    /// Original order: `Rand(100)` vs odds, 1-in-10 scuttle, escort room, crew.
    private func capture(_ id: Int, world: World, game: NovaGame, pilot: inout PlayerState) -> Result {
        var r = Result()
        let strs = game.stringList(2002)
        let capturedPers = world.ship(id: id)?.personID
        switch world.resolveCapture(shipID: id) {
        case .failed:
            r.messages.append(strs?.string(at: 125) ?? "Capture attempt failed.")
            return r
        case .selfDestructs:
            return selfDestruct(id, world: world, game: game)
        case .noRoom:
            r.messages.append(strs?.string(at: 124) ?? "You can't command any more escorts.")
            return r
        case let .joinsAsEscort(type, name), let .offerChoice(type, name):
            guard PilotEconomy.canAddEscort(pilot) else {
                r.messages.append(strs?.string(at: 124) ?? "You can't command any more escorts.")
                return r
            }
            panic = nil
            shipID = nil
            r.closed = true
            // A captured përs never spawns again (0x00423fa0).
            if let pid = capturedPers { pilot.recordPersDefeated(pid) }
            let choice = CaptureChoice(shipID: id, shipTypeID: type, name: name)
            // With no crew the player isn't asked; the prize escorts.
            if world.player.crew < 1 {
                r.messages.append(contentsOf: Self.useAsEscort(choice, world: world, game: game, pilot: &pilot))
            } else {
                r.choice = choice
            }
            return r
        }
    }


    public static func useAsEscort(_ cap: CaptureChoice, world: World, game: NovaGame,
                                   pilot: inout PlayerState) -> [String] {
        world.recruitCapturedEscort(shipID: cap.shipID)
        let name = cap.name.isEmpty ? (game.ship(cap.shipTypeID)?.name ?? "Escort") : cap.name
        let record = pilot.registerEscort(shipType: cap.shipTypeID, name: name, origin: .captured)
        world.ship(id: cap.shipID)?.escortRecordID = record.id
        applyOnCapture(shipType: cap.shipTypeID, game: game, pilot: &pilot)
        return [OriginalText(game: game).capturedAsEscortLine]   // #123
    }

    /// 0x00423fa0, STR# 2002 #304. The caller's world rebuild deactivates the captured ship. Default name: class + three digits 1-9.
    public static func takeCommand(_ cap: CaptureChoice, name: String?, world: World, game: NovaGame,
                                   pilot: inout PlayerState) -> [String] {
        let prizeCargo = world.ship(id: cap.shipID)?.cargo
        _ = PilotEconomy.takeCommandOfCapturedHull(&pilot, hull: cap.shipTypeID, game: game,
                                                   prizeCargo: prizeCargo)
        let line = game.stringList(2002)?.string(at: 304)
            ?? "You retained your old ship as an escort."
        pilot.shipName = name ?? world.capturedShipDefaultName(shipTypeID: cap.shipTypeID)
        return [line]
    }

    /// `shïp.OnCapture`, run whichever outcome is chosen.
    public static func applyOnCapture(shipType: Int, game: NovaGame, pilot: inout PlayerState) {
        guard let onCapture = game.ship(shipType)?.onCapture,
              !onCapture.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let engine = StoryEngine(game: game, player: pilot)
        engine.apply(set: onCapture, source: "shïp \(shipType) \"\(game.ship(shipType)?.name ?? "")\" OnCapture")
        pilot = engine.player
    }
}
