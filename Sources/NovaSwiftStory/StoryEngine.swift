import Foundation
import NovaSwiftKit
import NovaSwiftEngine

/// Story and mission runtime. Host effects go through `GameServices`.
public final class StoryEngine {
    public let game: NovaGame
    public internal(set) var player: PlayerState
    public weak var services: GameServices?
    /// Seeded from the pilot; `random(_:)` saves state back so per-event engines share one sequence.
    var rng: StoryRNG
    var scriptMission: MissionRes?
    var locatorCandidateMemo: [Int: Bool] = [:]

    public init(game: NovaGame, player: PlayerState,
                services: GameServices? = nil, seed: UInt64 = 0xE7CA11) {
        self.game = game
        self.player = player
        self.services = services
        self.rng = StoryRNG(seed: player.storyRandomState ?? seed)
    }

    func random(_ n: Int) -> Int {
        let v = rng.int(n)
        player.storyRandomState = rng.state
        return v
    }

    /// Varies by day and spöb but stable within a landing, so bar and BBS agree.
    public static func landingSeed(player: PlayerState, spobID: Int) -> UInt64 {
        var h = UInt64(bitPattern: Int64(player.date.julianDay)) &* 0x9E3779B97F4A7C15
        h ^= UInt64(bitPattern: Int64(spobID)) &* 0xD1B54A32D192ED03
        h ^= UInt64(player.pilotName.count) &* 0x2545F4914F6CDD1D
        return h == 0 ? 0xE7CA11 : h
    }


    public func evaluate(test expr: String) -> Bool {
        NCBTest(expr).evaluate(player)
    }

    func ncbSource(_ type: String, _ id: Int, _ name: String, _ field: String) -> String {
        name.isEmpty ? "\(type) \(id) \(field)" : "\(type) \(id) \"\(name)\" \(field)"
    }

    /// `source` (resource and field) is logged with every bit written, the only way to trace a bit later.
    /// `logBits` is false for repeated iterative crön passes.
    public func apply(set expr: String, source: String = "unattributed", logBits: Bool = true) {
        let ops = NCBSet.resolve(expr, pick: { random(2) })
        if ops.isEmpty, !expr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Log.ncb.error("NCB apply: expression yielded no operations: \"\(expr, privacy: .public)\" (from \(source, privacy: .public))")
        }
        for op in ops { execute(op, source: source, logBits: logBits) }
        if !ops.isEmpty, let moved = refreshSystemState() {
            services?.movePlayer(toSystem: moved, keepPosition: true)
        }
    }

    private func execute(_ op: NCBSetOp, source: String, logBits: Bool = true) {
        Log.ncb.debug("NCB execute: \(String(describing: op), privacy: .public) (from \(source, privacy: .public))")
        switch op {
        case .setBit(let n):
            let had = player.setBits.contains(n)
            player.setBit(n)
            if logBits {
                Log.ncb.notice("NCB bit b\(n, privacy: .public) SET by \(source, privacy: .public)\(had ? " (was already set)" : "")")
            }
        case .clearBit(let n):
            let had = player.setBits.contains(n)
            player.clearBit(n)
            if logBits {
                Log.ncb.notice("NCB bit b\(n, privacy: .public) CLEARED by \(source, privacy: .public)\(had ? "" : " (was already clear)")")
            }
        case .toggleBit(let n):
            player.toggleBit(n)
            let nowSet = player.setBits.contains(n)
            if logBits {
                Log.ncb.notice("NCB bit b\(n, privacy: .public) TOGGLED to \(nowSet ? "set" : "clear", privacy: .public) by \(source, privacy: .public)")
            }

        case .startMission(let id):  startMission(id)
        case .abortMission(let id):  abortMission(id, silent: true, manual: false)
        // `F` only latches failure; OnFailure waits for the return landing (0x00449370).
        case .failMission(let id):
            for i in player.activeMissions.indices where player.activeMissions[i].missionID == id {
                player.activeMissions[i].failed = true
            }

        case .grantOutfit(let id):
            let isAmmo = !(game.outfit(id)?.ammoFor.isEmpty ?? true)
            if isAmmo { services?.syncLiveMunitions(into: &player) }
            player.grantOutfit(id)
            if isAmmo { services?.reloadLiveMunitions(from: player) }
            if let o = game.outfit(id) {
                exploreNebulae(player.applyOutfitAcquisition(o, game: game, fromSystem: player.currentSystem))
            }
            services?.notify(.outfitGranted(outfitID: id))
        case .removeOutfit(let id):
            let isAmmo = !(game.outfit(id)?.ammoFor.isEmpty ?? true)
            if isAmmo { services?.syncLiveMunitions(into: &player) }
            player.removeOutfit(id)
            if isAmmo { services?.reloadLiveMunitions(from: player) }
            services?.notify(.outfitRemoved(outfitID: id))

        case .moveToSystem(let id, let keep):
            player.currentSystem = id
            player.exploredSystems.insert(id)
            services?.movePlayer(toSystem: id, keepPosition: keep)

        case .changeShip(let id, let mode):
            services?.syncLiveMunitions(into: &player)
            applyShipChange(to: id, mode: mode)
            services?.changePlayerShip(to: id, mode: mode)

        case .activateRank(let id):
            activateRank(id)
        case .deactivateRank(let id):
            deactivateRank(id)

        case .playSound(let id):
            services?.playSound(id: id)

        // `Y`/`U` don't run OnDestroy/OnRegen (0x00449370); OnRegen fires from the daily tick.
        case .destroyStellar(let id):
            player.markStellarShotDown(id, onDay: player.date.julianDay)
            services?.setStellarDestroyed(spobID: id, destroyed: true)
        case .regenerateStellar(let id):
            player.markStellarRegenerated(id)
            services?.setStellarDestroyed(spobID: id, destroyed: false)

        // `X` is discovery level 1: explored, services unknown.
        case .exploreSystem(let id):
            player.exploredSystems.insert(id)

        // `*` = old name; empty entry keeps it.
        case .changeShipTitle(let strID):
            if let title = randomStringListEntry(strID), !title.isEmpty {
                player.shipName = title.replacingOccurrences(of: "*", with: player.shipName)
            }

        // `Q` in flight shows at once; landed, closes the spaceport screen and shows at launch.
        case .leaveStellar(let msgStr):
            guard let strID = msgStr else { return }
            var msg = randomStringListEntry(strID) ?? ""
            if let m = scriptMission { msg = resolveMissionText(msg, for: m) }
            if player.landedSpob != nil {
                player.pendingLaunchMessage = msg
                services?.closeSpaceportScreen()
            } else if !msg.isEmpty {
                services?.showOverlayMessage(msg)
            }

        case .random(let choices):
            if choices.isEmpty { return }
            let pick = choices.count == 1 ? choices[0] : choices[random(choices.count)]
            execute(pick, source: source, logBits: logBits)
        }
    }

    /// 0x00427df0: Flags 0x0001 clears the govt's other ranks, 0x0010 lower-weight ones, sparing 0x0008.
    private func activateRank(_ id: Int) {
        if !player.activeRanks.contains(id) {
            player.activeRanks.insert(id)
            if let r = game.rank(id) {
                if r.flags & 0x0001 != 0 { clearSiblingRanks(of: r, lowerWeightOnly: false) }
                if r.flags & 0x0010 != 0 { clearSiblingRanks(of: r, lowerWeightOnly: true) }
            }
            services?.notify(.rankActivated(rankID: id))
        }
        player.recentRank = id
    }

    /// 0x00427f40: always clears, even permanent. Flags 0x0002 / 0x0020 cascade to others / lower-weight.
    private func deactivateRank(_ id: Int) {
        let wasActive = player.activeRanks.contains(id)
        player.deactivateRank(id, game: game)
        if wasActive { services?.notify(.rankDeactivated(rankID: id)) }
    }

    private func clearSiblingRanks(of rank: RankRes, lowerWeightOnly: Bool) {
        player.clearSiblingRanks(of: rank, lowerWeightOnly: lowerWeightOnly, game: game)
    }


    /// 0x00449370: `C` changes only the class (no new stock weapons); `E` adds the hull's fittings; `H` drops non-persistent first.
    /// E/H then clamp to ownership limits.
    private func applyShipChange(to shipID: Int, mode: ChangeShipMode) {
        player.shipType = shipID
        switch mode {
        case .keepOutfits:                     // C: the class only.
            break
        case .addDefaultOutfits:
            addHullFittings(ofShip: shipID)    // E: keep + the hull's own fittings.
            PilotEconomy.clampOwnedOutfitsToLimits(&player, galaxy: Galaxy(game: game))
        case .defaultOutfits:                  // H: drop non-persistent + fittings.
            dropNonPersistentOutfits()
            addHullFittings(ofShip: shipID)
            PilotEconomy.clampOwnedOutfitsToLimits(&player, galaxy: Galaxy(game: game))
        }
    }

    private func addHullFittings(ofShip shipID: Int) {
        guard let s = game.ship(shipID) else {
            Log.mission.error("addHullFittings: unknown ship id \(shipID)")
            return
        }
        PilotEconomy.grantHullFittings(&player, ship: s, game: game, seedBayFighters: false)
    }

    /// Persistent = `oütf.Flags` 0x0004 or 0x0020 (0x00449370 tests 0x24).
    private func dropNonPersistentOutfits() {
        for oid in Array(player.outfits.keys) where !isOutfitPersistent(oid) {
            player.outfits[oid] = nil
        }
    }

    private func isOutfitPersistent(_ outfitID: Int) -> Bool {
        guard let o = game.outfit(outfitID) else { return false }
        return o.persistsOnMissionShipChange || o.persistsOnShipTrade
    }


    public func isSystemVisible(_ systemID: Int) -> Bool {
        guard let test = game.system(systemID)?.visibility, !test.isEmpty else { return true }
        if NCBTest(test).evaluate(player) { return true }
        return systemID == player.currentSystem && Self.isForcedVisible(systemID, state: player, game: game)
    }

    public func hiddenSystemIDs() -> Set<Int> { game.hiddenSystemIDs(for: player) }

    public func owningSystem(ofSpob spobID: Int) -> Int? {
        game.systemContaining(spob: spobID, hidden: hiddenSystemIDs())
    }

    /// 0x00448090: a pilot in a hidden system moves to the first visible twin, else the twin root is forced visible while they stay.
    @discardableResult
    public func resolveCurrentSystemVisibility() -> Int? {
        let current = player.currentSystem
        guard !isSystemVisible(current) else { return nil }
        let hidden = game.hiddenSystemIDs(for: player)
        let target = game.visibleTwin(of: current, hidden: hidden) ?? game.reputationMap().root(of: current)
        guard target != current else { return nil }
        Log.mission.notice("player is in inactive system \(current, privacy: .public); moving to system \(target, privacy: .public)")
        player.currentSystem = target
        return target
    }

    static func isForcedVisible(_ systemID: Int, state: PlayerState, game: NovaGame) -> Bool {
        let map = game.reputationMap()
        guard map.root(of: systemID) == systemID else { return false }
        let gated = Dictionary(game.visibilityGatedSystems().map { ($0.id, $0.test) }, uniquingKeysWith: { a, _ in a })
        return (map.groups[systemID] ?? [systemID]).allSatisfy { id in
            guard let test = gated[id] else { return false }
            return !NCBTest(test).evaluate(state)
        }
    }

    /// 0x00432470 / 0x00448090: run after landing, launch, arrival and bit changes.
    @discardableResult
    public func refreshSystemState() -> Int? {
        player.shareTwinDiscovery(game.reputationMap())
        return resolveCurrentSystemVisibility()
    }


    /// The `Require` pool: ship, outfits, ranks and active cröns.
    public func activeContributeBits() -> UInt64 {
        var bits: UInt64 = game.ship(player.shipType)?.contribute ?? 0
        for (outfitID, qty) in player.ownedOutfits where qty > 0 {
            bits |= game.outfit(outfitID)?.contribute ?? 0
        }
        for rankID in player.activeRanks {
            bits |= game.rank(rankID)?.contribute ?? 0
        }
        for (cronID, rt) in player.cronRuntime where rt.contributes {
            bits |= game.cron(cronID)?.contribute ?? 0
        }
        return bits
    }


    public func advanceOneDay() { advanceDays(1) }

    /// Daily tick order (0x00466cb0): date, crön, deadlines, tribute, disasters, regeneration, salaries.
    /// Expired missions fail on the next flight pass; escort upkeep is separate.
    public func advanceDays(_ n: Int) {
        guard n > 0 else { return }
        for _ in 0..<n {
            player.date = player.date.adding(days: 1)
            evaluateCrons()
            payDailyTribute()
            evaluateDisasters()
            tickSystemDefenses()
            regenerateDestroyedStellars()
            payDailySalaries()
        }
    }

    /// 0x00466cb0: dominated garrisons regrow one ship on `Rand(450) == 0`.
    public func tickSystemDefenses() {
        if var delays = player.reinforcementRetriggerDays, !delays.isEmpty {
            for id in delays.keys.sorted() {
                let left = (delays[id] ?? 0) - 1
                delays[id] = left > 0 ? left : nil
            }
            player.reinforcementRetriggerDays = delays.isEmpty ? nil : delays
        }
        guard var garrisons = player.stellarGarrisons, !garrisons.isEmpty else { return }
        for spobID in garrisons.keys.sorted() where player.hasDominated(spobID) {
            guard let spob = game.spob(spobID), let count = garrisons[spobID],
                  count < spob.defenseTotal, rng.int(450) == 0 else { continue }
            garrisons[spobID] = count + 1
        }
        player.stellarGarrisons = garrisons
    }

    /// -1 `DeadTime`, or no stamp in old saves, waits for `U`.
    public func regenerateDestroyedStellars() {
        guard let stamps = player.stellarDestroyedOnDay, !stamps.isEmpty else { return }
        let now = player.date.julianDay
        for (spobID, destroyedOn) in stamps {
            guard let s = game.spob(spobID) else { continue }
            guard s.hasRegenerated(destroyedDayCount: destroyedOn, nowDayCount: now) else { continue }
            player.markStellarRegenerated(spobID)
            services?.setStellarDestroyed(spobID: spobID, destroyed: false)
            if !s.onRegen.isEmpty {
                apply(set: s.onRegen, source: ncbSource("spöb", spobID, s.name, "OnRegen"))
            }
            Log.mission.notice("Stellar \(spobID, privacy: .public) regenerated after \(now - destroyedOn, privacy: .public) days")
        }
    }

    public func stellarShotDown(_ spobID: Int) {
        guard !player.isStellarDestroyed(spobID) else { return }
        player.markStellarShotDown(spobID, onDay: player.date.julianDay)
        services?.setStellarDestroyed(spobID: spobID, destroyed: true)
        if let s = game.spob(spobID), !s.onDestroy.isEmpty {
            apply(set: s.onDestroy, source: ncbSource("spöb", spobID, s.name, "OnDestroy"))
        }
        Log.mission.notice("Stellar \(spobID, privacy: .public) destroyed by weapon fire")
    }

    /// 0x00424f90: inactive rolls `rand(100)+1 ≤ Freq` then `ActivateOn`; no re-roll the day it expires. `Stellar` -1 = random inhabited; -2 and other < 128 inert.
    public func evaluateDisasters() {
        var active = player.activeDisasters ?? [:]
        var picked = player.disasterStellars ?? [:]
        var expiredToday: Set<Int> = []
        for (oopsID, expiry) in active where player.date >= expiry {
            active[oopsID] = nil
            picked[oopsID] = nil
            expiredToday.insert(oopsID)
        }
        for o in game.oopses().sorted(by: { $0.id < $1.id }) {
            guard active[o.id] == nil, !expiredToday.contains(o.id) else { continue }
            guard o.stellar == -1 || o.stellar >= 128 else { continue }
            guard o.duration > 0, rng.chance(percent: o.freq) else { continue }
            if !o.activateOn.isEmpty, !NCBTest(o.activateOn).evaluate(player) { continue }
            if o.stellar == -1 {
                let inhabited = game.spobs().filter { !$0.isUninhabited }.map(\.id).sorted()
                guard !inhabited.isEmpty else { continue }
                picked[o.id] = inhabited[rng.int(inhabited.count)]
            }
            active[o.id] = player.date.adding(days: o.duration)
            Log.mission.debug("disaster \(o.id) '\(o.name, privacy: .public)' triggered until \(String(describing: active[o.id]), privacy: .public)")
            services?.notify(.disasterTriggered(oopsID: o.id))
        }
        player.activeDisasters = active
        player.disasterStellars = picked.isEmpty ? nil : picked
    }

    public func dominateStellar(_ spobID: Int) {
        guard !player.hasDominated(spobID) else { return }
        player.dominate(spobID)
        if let spob = game.spob(spobID), !spob.onDominate.isEmpty {
            apply(set: spob.onDominate, source: ncbSource("spöb", spobID, spob.name, "OnDominate"))
        }
        services?.notify(.stellarDominated(spobID: spobID))
    }

    public func releaseStellar(_ spobID: Int) {
        guard player.hasDominated(spobID) else { return }
        player.releaseDomination(spobID)
        if let spob = game.spob(spobID), !spob.onRelease.isEmpty {
            apply(set: spob.onRelease, source: ncbSource("spöb", spobID, spob.name, "OnRelease"))
        }
        services?.notify(.stellarReleased(spobID: spobID))
    }

    /// Add each dominated stellar's daily tribute to the player's credits — the
    /// authentic EV Nova behavior (tribute accrues automatically as the day clock
    /// advances; it is *not* collected by landing). A stellar's `Tribute` field of
    /// `-1`/`0` means the default payout, `1000 × TechLevel` (`dailyTributeAmount`).
    func payDailyTribute() {
        guard let dominated = player.dominatedStellars, !dominated.isEmpty else { return }
        var payout = 0
        for spobID in dominated {
            guard let spob = game.spob(spobID) else { continue }
            payout += spob.dailyTributeAmount
        }
        if payout > 0 { player.credits += payout }
    }

    /// 0x004232d0: one period per spaceport departure (0x004229d0), `travelDays` per jump (0x0044f3d0). Hired only, `trunc(cost × 0.01)`, disabled skipped.
    /// Unpaid escorts defect (freighters take cargo), STR# 2002 #302/#303.
    @discardableResult
    public func processEscortPayroll(periods: Int, skipping disabled: Set<Int> = []) -> Int {
        guard periods > 0 else { return 0 }
        var defected = 0
        var charged = 0
        for _ in 0..<periods {
            for escort in player.escortWing where escort.origin == .hired && !disabled.contains(escort.id) {
                guard player.credits >= escort.dailyFee else {
                    defected += 1
                    if escort.missionID == nil, let hull = game.ship(escort.shipType), hull.inherentAI < 3 {
                        PilotEconomy.transferCargoToEscort(&player, recipientHolds: hull.cargoSpace,
                                                          missionCargo: carriedMissionCargo(),
                                                          galaxy: Galaxy(game: game))
                    }
                    player.removeEscort(id: escort.id)
                    services?.notify(.escortDeparted(escortID: escort.id, name: escort.name))
                    continue
                }
                player.credits -= escort.dailyFee
                charged += escort.dailyFee
            }
        }
        if charged > 0 { services?.notify(.escortDailyFeeCharged(total: charged)) }
        if defected > 0, let s = stringListEntry(2002, index: defected == 1 ? 302 : 303), !s.isEmpty {
            services?.showStoryText(s, title: "")
        }
        return defected
    }


    /// 0x00446150 action 6: only with Flags 0x0100.
    public func activeMissionMapSystem(_ missionID: Int) -> Int? {
        guard let am = player.activeMissions.first(where: { $0.missionID == missionID }),
              let m = game.mission(missionID), m.flags1 & 0x0100 != 0,
              let spob = am.travelSpobID ?? returnStellar(of: am, m) else { return nil }
        return owningSystem(ofSpob: spob)
    }

    func stringListEntry(_ strID: Int, index: Int) -> String? {
        game.stringList(strID)?.string(at: index)
    }

    public struct MissionSummary: Identifiable, Hashable, Sendable {
        public let id: Int                 // missionID
        public let name: String
        public let payload: String         // one-line "quick brief" (dësc pitch, trimmed)
        public let objective: String
        public let destinationSpobID: Int? // where to fly next
        public let destinationSpob: String // stellar name ("" if none)
        public let destinationSystemID: Int?
        public let destinationSystem: String
        public let deadline: GameDate?
        public let canAbort: Bool
        public let failed: Bool
    }

    func missionsInSlotOrder() -> [ActiveMission] {
        player.activeMissions.enumerated()
            .sorted { ($0.element.slot ?? $0.offset, $0.offset) < ($1.element.slot ?? $1.offset, $1.offset) }
            .map(\.element)
    }

    public func activeMissionSummaries() -> [MissionSummary] {
        missionsInSlotOrder().compactMap { am in
            guard let m = game.mission(am.missionID) else { return nil }
            // Flags 0x0400: runs but isn't listed.
            guard !m.invisible else { return nil }
            let targetSpob: Int?
            if !am.visitedTravelStellar, let t = am.travelSpobID {
                targetSpob = t
            } else {
                targetSpob = returnStellar(of: am, m) ?? am.travelSpobID
            }
            let sys = targetSpob.flatMap { owningSystem(ofSpob: $0) }.flatMap { game.system($0) }
            return MissionSummary(
                id: am.missionID,
                name: resolveMissionText(m.displayName, for: m, active: am),
                payload: missionQuickBrief(for: m, active: am),
                objective: missionObjective(m: m, am: am, targetSpob: targetSpob),
                destinationSpobID: targetSpob,
                destinationSpob: targetSpob.flatMap { game.spob($0)?.displayName } ?? "",
                destinationSystemID: sys?.id,
                destinationSystem: sys?.displayName ?? "",
                deadline: am.deadline,
                canAbort: m.canAbort,
                failed: am.isFailed)
        }
    }

    private func missionObjective(m: MissionRes, am: ActiveMission, targetSpob: Int?) -> String {
        var parts: [String] = []
        if m.hasShipObjective {
            let verb = shipGoalVerb(m.shipGoal)
            if am.objectiveComplete ?? false {
                parts.append("\(verb) ships — done ✓")
            } else {
                switch m.shipGoal {
                case .escort, .observe:
                    parts.append("\(verb) \(m.shipCount) ship\(m.shipCount == 1 ? "" : "s")")
                default:
                    let total = max(1, m.shipCount)
                    parts.append("\(verb) ships (\(min(total, goalProgress(m, am)))/\(total))")
                }
            }
        }
        if let t = targetSpob, let name = game.spob(t)?.displayName {
            if am.isCarryingCargo, !am.visitedTravelStellar {
                parts.append("Deliver cargo to \(name)")
            } else if !am.visitedTravelStellar, am.travelSpobID == t {
                parts.append("Travel to \(name)")
            } else {
                parts.append("Report to \(name)")
            }
        }
        return parts.isEmpty ? "See mission briefing" : parts.joined(separator: " · ")
    }

    private func goalProgress(_ m: MissionRes, _ am: ActiveMission) -> Int {
        switch m.shipGoal {
        case .destroy:        return am.shipsDestroyed ?? 0
        case .disable:        return am.shipsDisabled ?? 0
        case .board, .rescue: return am.shipsBoarded ?? 0
        case .chaseOff:       return (am.shipsChasedOff ?? 0) + (am.shipsDestroyed ?? 0)
        default:              return 0
        }
    }

    private func shipGoalVerb(_ goal: MissionShipGoal) -> String {
        switch goal {
        case .destroy: return "Destroy"
        case .disable: return "Disable"
        case .board:   return "Board"
        case .escort:  return "Escort"
        case .observe: return "Observe"
        case .rescue:  return "Rescue"
        case .chaseOff: return "Drive off"
        case .none:    return "Deal with"
        }
    }

    private func missionQuickBrief(for m: MissionRes, active: ActiveMission) -> String {
        guard m.quickBriefText >= 128 else { return "" }
        return resolveMissionText(game.descText(m.quickBriefText, context: textContext), for: m, active: active)
    }

    /// 0x004aa980: travel system (return once that leg is done) unless Flags 0x0002; Flags 0x0200 adds the ship system.
    public func missionDestinationSystemIDs() -> [Int] {
        missionMarks().map(\.systemID)
    }

    public func missionDestinations() -> [(systemID: Int, names: [String])] {
        var order: [Int] = []
        var names: [Int: [String]] = [:]
        for mark in missionMarks() {
            if names[mark.systemID] == nil { order.append(mark.systemID) }
            names[mark.systemID, default: []].append(mark.name)
        }
        return order.map { (systemID: $0, names: names[$0] ?? []) }
    }

    private func missionMarks() -> [(systemID: Int, name: String)] {
        var marks: [(systemID: Int, name: String)] = []
        for am in missionsInSlotOrder() {
            guard let m = game.mission(am.missionID) else { continue }
            let name = resolveMissionText(m.displayName, for: m, active: am)
            func active(_ spob: Int?) -> Int? {
                spob.flatMap { game.systemContaining(spob: $0) }
            }
            var sys = active(am.travelSpobID)
            if let ret = am.returnSpobID, ret != am.travelSpobID, am.visitedTravelStellar,
               let r = active(ret) {
                sys = r
            }
            let hidden = m.flags1 & 0x0002 != 0
            if let sys, !hidden { marks.append((sys, name)) }
            if m.flags1 & 0x0200 != 0, !hidden, m.shipCount > 0,
               let shipSys = am.shipSystemID, shipSys >= 0, let v = visibleTwin(shipSys) {
                marks.append((v, name))
            }
        }
        return marks
    }

    var textContext: NovaTextContext {
        NovaTextContext(isBitSet: { [player] in player.setBits.contains($0) },
                        isMale: player.isMale)
    }
}
