import Foundation

public struct ActiveMission: Codable, Hashable, Sendable {
    public let missionID: Int
    public var acceptedDate: GameDate
    public var deadline: GameDate?      // nil = no time limit

    public var cargoPickedUp: Bool
    public var shipObjectivesRemaining: Int
    public var visitedTravelStellar: Bool

    /// Random selectors resolve once at accept. nil = no match or old save.
    public var travelSpobID: Int?
    public var returnSpobID: Int?

    /// `CargoType` 1000 and `CargoQty <= -2` are rolled once at accept; nil = use the mïsn fields.
    public var resolvedCargoType: Int?
    public var resolvedCargoQty: Int?

    /// Meaning of `ShipSyst` -1 and anchor for -5.
    public var acceptSystemID: Int?

    // Original per-slot runtime (0x0043f100, 0x00443c60). Optional for old saves.

    /// Stays listed until landing at the return stellar.
    public var failed: Bool?
    public var objectiveComplete: Bool?
    /// The original's goal counters A, B, C, E.
    public var shipsDestroyed: Int?
    public var shipsBoarded: Int?
    public var shipsDisabled: Int?
    public var shipsChasedOff: Int?
    public var shipsSighted: Bool?
    public var cargoDelivered: Bool?
    public var shipNameEntry: Int?
    /// A mission started twice by `S` has two slots.
    public var serial: Int?
    /// nil = full `AuxShipCount`.
    public var auxShipsRemaining: Int?
    /// -6 follows the player; nil = none or old save.
    public var shipSystemID: Int?
    public var shipSystemResolved: Bool?
    /// mïsn Flags 0x0800; nil = each rolls its own.
    public var lockedShipType: Int?
    public var shipSubtitleEntry: Int?
    public var slot: Int?

    public var isFailed: Bool { failed ?? false }
    public var isCarryingCargo: Bool { cargoPickedUp && !(cargoDelivered ?? false) }

    public init(missionID: Int, acceptedDate: GameDate, deadline: GameDate?,
                cargoPickedUp: Bool, shipObjectivesRemaining: Int,
                visitedTravelStellar: Bool = false,
                travelSpobID: Int? = nil, returnSpobID: Int? = nil,
                resolvedCargoType: Int? = nil, resolvedCargoQty: Int? = nil,
                acceptSystemID: Int? = nil) {
        self.missionID = missionID
        self.acceptedDate = acceptedDate
        self.deadline = deadline
        self.cargoPickedUp = cargoPickedUp
        self.shipObjectivesRemaining = shipObjectivesRemaining
        self.visitedTravelStellar = visitedTravelStellar
        self.travelSpobID = travelSpobID
        self.returnSpobID = returnSpobID
        self.resolvedCargoType = resolvedCargoType
        self.resolvedCargoQty = resolvedCargoQty
        self.acceptSystemID = acceptSystemID
    }
}

public struct CronRuntime: Codable, Hashable, Sendable {
    public let cronID: Int
    public var startedDate: GameDate?
    public var endDate: GameDate?
    public var earliestStart: GameDate?
    /// Holding for `PreHoldoff`; nil = not pending.
    public var pendingStart: GameDate?

    /// Original counters (0x00439500); `duration` -1 once ended. nil in old saves, converted on first use.
    public var active: Bool?
    public var holdoff: Int?
    public var duration: Int?

    public init(cronID: Int, startedDate: GameDate? = nil, endDate: GameDate? = nil,
                earliestStart: GameDate? = nil, pendingStart: GameDate? = nil) {
        self.cronID = cronID
        self.startedDate = startedDate
        self.endDate = endDate
        self.earliestStart = earliestStart
        self.pendingStart = pendingStart
    }

    /// For news; Contribute uses `contributes`.
    public var isActive: Bool { active ?? (startedDate != nil) }

    public var contributes: Bool { isActive && (holdoff ?? 0) < 1 }
}

/// 0x0043d240: resolved once per landing so offer, list and mission agree.
public struct MissionTargets: Codable, Hashable, Sendable {
    public var travelSpob: Int?
    public var returnSpob: Int?
    public var cargoType: Int
    public var cargoQty: Int
    public var deadline: GameDate?

    public init(travelSpob: Int?, returnSpob: Int?, cargoType: Int, cargoQty: Int, deadline: GameDate?) {
        self.travelSpob = travelSpob
        self.returnSpob = returnSpob
        self.cargoType = cargoType
        self.cargoQty = cargoQty
        self.deadline = deadline
    }
}

public struct MissionOfferState: Codable, Sendable {
    public var rollSeed: UInt64 = 0
    public var zeroedRolls: Set<Int> = []
    public var targets: [Int: MissionTargets] = [:]
    public var listStellar: Int?
    public var removed: Set<Int> = []
    public var shown: Set<Int> = []
    public var context: Int?
    /// 0x0043cf00: list 0 mission computer, list 1 other locations. Accepts only remove.
    public var computerList: [Int]?
    public var laneList: [Int]?

    public init() {}
}

public enum EscortOrigin: String, Codable, Sendable {
    case hired
    case captured
    case mission
}

/// Persistent escort; live `World.playerEscorts` are respawned from these by `id`.
public struct EscortRecord: Codable, Hashable, Sendable, Identifiable {
    /// Not a shïp id or entityID.
    public var id: Int
    public var shipType: Int
    public var name: String
    public var origin: EscortOrigin
    public var hireFee: Int
    public var dailyFee: Int
    public var missionID: Int?
    /// ShipState +0xBF; applied on leaving a shipyard stellar.
    public var pendingUpgradeTo: Int?
    /// ShipState +0xBE; exclusive with `pendingUpgradeTo`.
    public var pendingSale: Bool?

    public init(id: Int, shipType: Int, name: String, origin: EscortOrigin,
                hireFee: Int = 0, dailyFee: Int = 0, missionID: Int? = nil,
                pendingUpgradeTo: Int? = nil) {
        self.id = id
        self.shipType = shipType
        self.name = name
        self.origin = origin
        self.hireFee = hireFee
        self.dailyFee = dailyFee
        self.missionID = missionID
        self.pendingUpgradeTo = pendingUpgradeTo
    }
}

public struct EscortHireTally: Codable, Sendable {
    public var day: Int
    public var spob: Int
    public var counts: [Int: Int]   // shïp id → hired today
    public init(day: Int, spob: Int, counts: [Int: Int] = [:]) {
        self.day = day
        self.spob = spob
        self.counts = counts
    }
}

/// The original redraws each roll daily and on buy/hire (0x00492f30); rolls here derive from the date, so a redraw is a counter.
public struct StockRerolls: Codable, Sendable, Equatable {
    public var day: Int
    public var ships: [Int: Int] = [:]   // shïp id → shipyard redraws today
    public var hires: [Int: Int] = [:]   // shïp id → bar redraws today
    public init(day: Int) { self.day = day }
}

public struct PlayerState: Codable, Sendable {
    public var pilotName: String
    public var nickname: String?
    public var isMale: Bool
    public var unregisteredDays: Int
    /// Off: the player and direct escorts fly at 1.5× top speed.
    public var strictPlay: Bool?
    public var isStrictPlay: Bool { strictPlay ?? false }
    /// chär DatePrefix/Suffix, copied at creation (pilot +0x5ede / +0x5eee).
    public var datePrefix: String?
    public var dateSuffix: String?

    public var credits: Int
    public var shipType: Int              // shïp id
    public var shipName: String
    public var outfits: [Int: Int]        // outfit id → quantity owned
    public var cargo: [Int: Int]          // cargo/commodity type → tons held

    public var rosterID: UUID?

    public var currentSystem: Int
    /// Docked stellar at last save, cleared on takeoff.
    public var landedSpob: Int?
    /// Restores in-flight saves; `landedSpob` takes priority.
    public var shipPositionX: Double?
    public var shipPositionY: Double?
    public var shipHeading: Double?
    public var exploredSystems: Set<Int>
    /// Map reveals. The original gives them discovery level 2, so they count as explored (`isSystemExplored`).
    public var chartedSystems: Set<Int>?
    /// 100 = one jump; nil = full.
    public var fuel: Double?
    /// Damage persists across landings; only inhabited ports repair. nil = full.
    public var armor: Double?
    public var shield: Double?

    public var persGrudges: Set<Int>?
    public var defeatedPers: Set<Int>?
    public var shownPersQuotes: Set<Int>?

    public var combatRating: Int
    /// One reputation per system (±32000, missing = 0). nil only before `migrateLegalRecordIfNeeded`.
    public var systemReputation: [Int: Int]?
    /// Legacy, read-only: seeds the migration.
    public var legalRecord: [Int: Int]
    public var localLegalRecord: [Int: [Int: Int]]?
    public var activeRanks: Set<Int>      // ränk ids currently held
    /// `spöb` ids the player has dominated via Demand Tribute. Each pays its
    /// `spöb.Tribute` (credits/day) automatically as the galaxy clock advances
    /// (see `StoryEngine.payDailyTribute`). Optional so pilots saved before this
    /// feature still decode (treated as empty).
    public var dominatedStellars: Set<Int>?
    public var destroyedStellars: Set<Int>?
    /// For weapon-destroyed stellars only, to time `spöb.DeadTime`. Story (`Y`) destruction is undone only by `U`.
    public var stellarDestroyedOnDay: [Int: Int]?
    /// The original keeps live Strength across visits.
    public var stellarStrengthLeft: [Int: Double]?

    public var escorts: [EscortRecord]?
    /// `OriginalEscortCommand` codes per category, -1 = never ordered. Original block 2 +0x5d90.
    public var escortCategoryOrders: [Int]?
    public var nextEscortRecordID: Int?

    public var barOfferDays: [Int: Int]? = nil

    public func stockRerollCount(shipType: Int, hire: Bool, day: Int) -> Int {
        guard let r = stockRerolls, r.day == day else { return 0 }
        return (hire ? r.hires : r.ships)[shipType] ?? 0
    }

    public mutating func rerollStock(shipType: Int, hire: Bool, day: Int) {
        var r = stockRerolls?.day == day ? stockRerolls! : StockRerolls(day: day)
        if hire { r.hires[shipType, default: 0] += 1 } else { r.ships[shipType, default: 0] += 1 }
        stockRerolls = r
    }

    public var escortHireTally: EscortHireTally? = nil

    public func escortsHired(shipType: Int, spob: Int, day: Int) -> Int {
        guard let t = escortHireTally, t.day == day, t.spob == spob else { return 0 }
        return t.counts[shipType] ?? 0
    }

    public mutating func recordEscortHire(shipType: Int, spob: Int, day: Int) {
        if var t = escortHireTally, t.day == day, t.spob == spob {
            t.counts[shipType, default: 0] += 1
            escortHireTally = t
        } else {
            escortHireTally = EscortHireTally(day: day, spob: spob, counts: [shipType: 1])
        }
    }

    public var setBits: Set<Int>          // the NCB control-bit vector
    public var date: GameDate
    public var activeMissions: [ActiveMission]
    public var completedMissions: Set<Int>
    public var failedMissions: Set<Int>
    public var cronRuntime: [Int: CronRuntime]  // cron id → its runtime state
    public var activeDisasters: [Int: GameDate]?
    /// `max(ReinfIntrval, 1)` after a call, 1 after a ModType 44 inhibitor.
    public var reinforcementRetriggerDays: [Int: Int]?
    /// Ships left per spöb; absent = full DefCount. Dominated stellars regrow +1 a day at 1 in 450.
    public var stellarGarrisons: [Int: Int]?

    /// nil = old save listing only bought outfits; `migrateHullFittings` tops it up once. New key on purpose: `hullDefaultsGranted` pilots still need the weapons.
    public var hullFittingsGranted: Bool? = nil

    // MARK: Original mission runtime (missions batch). Optional for save-compat.

    /// One sequence per pilot, like the original's global RNG.
    public var storyRandomState: UInt64? = nil
    public var recentRank: Int? = nil
    public var missionOffers: MissionOfferState? = nil
    /// Exploration level 2.
    public var landedSystems: Set<Int>? = nil
    public var pendingLaunchMessage: String? = nil
    public var nextMissionSerial: Int? = nil
    public var exploredNebulae: Set<Int>? = nil

    /// Original `DAT_005914b8` +6, written only for timed missions (0x0043f100) and never cleared, so untimed missions show the old date in `<DL>`.
    public var slotDeadlines: [Int: GameDate]? = nil

    public static let missionSlotCount = 16

    /// öops id to spöb id, for `Stellar = -1` (0x00424f90).
    public var disasterStellars: [Int: Int]? = nil

    public var stockRerolls: StockRerolls? = nil

    /// Hull stock weapons and ammo (0x004b3350): in `outfits` but not owned (no trade-in, Contribute or sale) until `promoteStockBank` (0x00462ec0).
    public var stockBank: [Int: Int]? = nil
    /// `DAT_007d4c08` (0x00491950).
    public var visitChartBought: Bool? = nil
    public var visitAmnestyBought: Bool? = nil

    public func bankedCount(_ id: Int) -> Int { min(stockBank?[id] ?? 0, outfits[id] ?? 0) }
    public func ownedCount(_ id: Int) -> Int { max(0, (outfits[id] ?? 0) - bankedCount(id)) }
    public var ownedOutfits: [Int: Int] {
        guard let bank = stockBank, !bank.isEmpty else { return outfits }
        var out: [Int: Int] = [:]
        for (id, n) in outfits {
            let owned = n - min(bank[id] ?? 0, n)
            if owned > 0 { out[id] = owned }
        }
        return out
    }
    public mutating func promoteStockBank() { stockBank = nil }

    public init(pilotName: String = "Captain",
                isMale: Bool = true,
                shipType: Int = 128,
                shipName: String = "",
                credits: Int = 0,
                currentSystem: Int = 128,
                date: GameDate = .defaultStart) {
        self.pilotName = pilotName
        self.isMale = isMale
        self.unregisteredDays = 0
        self.credits = credits
        self.shipType = shipType
        self.shipName = shipName
        self.outfits = [:]
        self.cargo = [:]
        self.currentSystem = currentSystem
        self.exploredSystems = [currentSystem]
        self.chartedSystems = []
        self.combatRating = 0
        self.systemReputation = [:]
        self.legalRecord = [:]
        self.activeRanks = []
        self.setBits = []
        self.date = date
        self.activeMissions = []
        self.completedMissions = []
        self.failedMissions = []
        self.cronRuntime = [:]
        self.activeDisasters = [:]
    }


    public func activeMission(_ id: Int) -> ActiveMission? {
        activeMissions.first { $0.missionID == id }
    }
    public func isMissionActive(_ id: Int) -> Bool { activeMission(id) != nil }

    public var usedCargoSpace: Int { cargo.values.reduce(0, +) }


    public mutating func setBit(_ n: Int)    { setBits.insert(n) }
    public mutating func clearBit(_ n: Int)  { setBits.remove(n) }
    public mutating func toggleBit(_ n: Int) {
        if setBits.contains(n) { setBits.remove(n) } else { setBits.insert(n) }
    }

    public mutating func grantOutfit(_ id: Int, count: Int = 1) {
        outfits[id, default: 0] += count
    }
    public mutating func removeOutfit(_ id: Int, count: Int = 1) {
        let remaining = (outfits[id] ?? 0) - count
        if remaining > 0 { outfits[id] = remaining } else { outfits[id] = nil }
    }

    public func isStellarDestroyed(_ id: Int) -> Bool { destroyedStellars?.contains(id) ?? false }
    public mutating func markStellarDestroyed(_ id: Int) {
        destroyedStellars = (destroyedStellars ?? []).union([id])
    }
    public mutating func markStellarRegenerated(_ id: Int) {
        destroyedStellars?.remove(id)
        stellarDestroyedOnDay?[id] = nil
        stellarStrengthLeft?[id] = nil
    }
    /// Starts the `DeadTime` timer; story `Y` differs.
    public mutating func markStellarShotDown(_ id: Int, onDay day: Int) {
        markStellarDestroyed(id)
        stellarStrengthLeft?[id] = nil
        stellarDestroyedOnDay = (stellarDestroyedOnDay ?? [:]).merging([id: day]) { old, _ in old }
    }

    public func hasDominated(_ id: Int) -> Bool { dominatedStellars?.contains(id) ?? false }
    public mutating func dominate(_ id: Int) { dominatedStellars = (dominatedStellars ?? []).union([id]) }
    public mutating func releaseDomination(_ id: Int) { dominatedStellars?.remove(id) }


    public var escortWing: [EscortRecord] { escorts ?? [] }
    public var hiredEscorts: [EscortRecord] { escortWing.filter { $0.origin == .hired } }
    public var totalDailyEscortFee: Int { hiredEscorts.reduce(0) { $0 + $1.dailyFee } }

    @discardableResult
    public mutating func addEscort(_ record: EscortRecord) -> EscortRecord {
        escorts = (escorts ?? []) + [record]
        return record
    }
    @discardableResult
    public mutating func registerEscort(shipType: Int, name: String, origin: EscortOrigin,
                                        hireFee: Int = 0, dailyFee: Int = 0,
                                        missionID: Int? = nil) -> EscortRecord {
        let newID = nextEscortRecordID ?? 1
        nextEscortRecordID = newID + 1
        return addEscort(EscortRecord(id: newID, shipType: shipType, name: name,
                                      origin: origin, hireFee: hireFee, dailyFee: dailyFee,
                                      missionID: missionID))
    }
    @discardableResult
    public mutating func removeEscort(id: Int) -> EscortRecord? {
        guard let idx = escorts?.firstIndex(where: { $0.id == id }) else { return nil }
        return escorts?.remove(at: idx)
    }
    public func escort(id: Int) -> EscortRecord? { escortWing.first { $0.id == id } }
    public mutating func setPendingEscortUpgrade(id: Int, to newShipType: Int) {
        guard let idx = escorts?.firstIndex(where: { $0.id == id }) else { return }
        escorts?[idx].pendingUpgradeTo = newShipType
        escorts?[idx].pendingSale = nil                  // the two marks are exclusive
    }
    public mutating func setPendingEscortSale(id: Int) {
        guard let idx = escorts?.firstIndex(where: { $0.id == id }) else { return }
        escorts?[idx].pendingSale = true
        escorts?[idx].pendingUpgradeTo = nil
    }
    public mutating func clearPendingEscortSale(id: Int) {
        guard let idx = escorts?.firstIndex(where: { $0.id == id }) else { return }
        escorts?[idx].pendingSale = nil
    }
    public mutating func clearPendingEscortUpgrade(id: Int) {
        guard let idx = escorts?.firstIndex(where: { $0.id == id }) else { return }
        escorts?[idx].pendingUpgradeTo = nil
    }
    public mutating func upgradeEscort(id: Int, to newShipType: Int, dailyFee newDaily: Int) {
        guard let idx = escorts?.firstIndex(where: { $0.id == id }) else { return }
        escorts?[idx].shipType = newShipType
        escorts?[idx].pendingUpgradeTo = nil
        if escorts?[idx].origin == .hired { escorts?[idx].dailyFee = newDaily }
    }

    public func isSystemCharted(_ id: Int) -> Bool { chartedSystems?.contains(id) ?? false }

    public mutating func chartSystems<S: Sequence>(_ ids: S) where S.Element == Int {
        chartedSystems = (chartedSystems ?? []).union(ids)
    }

    public func reputation(atSystem system: Int) -> Int { systemReputation?[system] ?? 0 }

    public var reputationHere: Int { reputation(atSystem: currentSystem) }

    public func legacyStanding(govt: Int, atSystem system: Int) -> Int {
        legalRecord[govt, default: 0] + (localLegalRecord?[govt]?[system] ?? 0)
    }

    public func persHoldsGrudge(_ id: Int) -> Bool { persGrudges?.contains(id) ?? false }
    public func isPersDefeated(_ id: Int) -> Bool { defeatedPers?.contains(id) ?? false }
    public mutating func recordPersGrudge(_ id: Int) { persGrudges = (persGrudges ?? []).union([id]) }
    public mutating func recordPersDefeated(_ id: Int) { defeatedPers = (defeatedPers ?? []).union([id]) }
    public mutating func markPersQuoteShown(_ id: Int) { shownPersQuotes = (shownPersQuotes ?? []).union([id]) }
    public func wasPersQuoteShown(_ id: Int) -> Bool { shownPersQuotes?.contains(id) ?? false }
}


extension PlayerState: NCBTestContext {
    public func isBitSet(_ n: Int) -> Bool { setBits.contains(n) }
    public func hasOutfit(_ id: Int) -> Bool { ownedCount(id) > 0 }
    /// Visited, `X`-revealed or charted.
    public func isSystemExplored(_ id: Int) -> Bool {
        exploredSystems.contains(id) || (chartedSystems?.contains(id) ?? false)
    }
    public var playerIsMale: Bool { isMale }
}
