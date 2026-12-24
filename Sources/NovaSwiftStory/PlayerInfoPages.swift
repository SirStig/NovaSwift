import Foundation
import NovaSwiftKit

/// 0x0049a540, 0x0049c050; labels from STR# 2002 / 134 / 137 / 138.
public struct PlayerInfoPages {
    public let game: NovaGame
    public let player: PlayerState
    private let text: OriginalText

    public init(game: NovaGame, player: PlayerState) {
        self.game = game
        self.player = player
        self.text = OriginalText(game: game)
    }

    public struct ShipFigures: Sendable {
        public var turnDegPerTick: Int
        public var thrustPerTick2: Double
        /// px/tick, includes the non-strict ×1.5.
        public var maxSpeedPerTick: Double
        public var shield: Double, maxShield: Double
        public var armor: Double, maxArmor: Double
        public var destroyed: Bool
        public var fuel: Double

        public init(turnDegPerTick: Int, thrustPerTick2: Double, maxSpeedPerTick: Double,
                    shield: Double, maxShield: Double, armor: Double, maxArmor: Double,
                    destroyed: Bool, fuel: Double) {
            self.turnDegPerTick = turnDegPerTick
            self.thrustPerTick2 = thrustPerTick2
            self.maxSpeedPerTick = maxSpeedPerTick
            self.shield = shield
            self.maxShield = maxShield
            self.armor = armor
            self.maxArmor = maxArmor
            self.destroyed = destroyed
            self.fuel = fuel
        }
    }

    public struct Row: Hashable, Sendable {
        public let label: String
        public let value: String
    }


    public func leftColumn(_ ship: ShipFigures?) -> [Row] {
        let na = text.misc(396)
        var rows = [
            Row(label: text.misc(251), value: player.pilotName),
            Row(label: text.misc(252), value: text.date(for: player)),
            Row(label: text.misc(253), value: game.system(player.currentSystem)?.displayName ?? ""),
            Row(label: text.misc(326), value: LegalStatus.label(inSystem: player.currentSystem, player: player,
                                                                game: game, requireUsableDestination: true)),
            Row(label: text.misc(254), value: text.combatRating(player.combatRating)),
        ]
        guard let ship else { return rows }
        let shield = ship.maxShield <= 0 ? na
            : ship.shield <= 0 ? text.misc(15)
            : "\(Int((ship.shield / ship.maxShield * 100).rounded()))%"
        let armor = ship.destroyed ? text.misc(261)
            : ship.maxArmor <= 0 ? na
            : "\(Int((ship.armor / ship.maxArmor * 100).rounded()))%"
        rows.append(Row(label: text.misc(12), value: shield))
        rows.append(Row(label: text.misc(17), value: armor))
        rows.append(Row(label: text.misc(8), value: energy(ship.fuel)))
        return rows
    }

    func energy(_ fuel: Double) -> String {
        let jumps = Int(fuel / 100)
        if jumps < 1 { return fuel > 0 ? "\(text.misc(9)) \(text.misc(263))" : "0 \(text.misc(240))" }
        var s = "\(jumps) \(text.misc(jumps == 1 ? 239 : 240))"
        if fuel.truncatingRemainder(dividingBy: 100) >= 1 { s += " \(text.misc(262)) \(text.misc(9))" }
        return s
    }

    /// Turn × 30 °/sec, thrust × 2500, speed × 100 (× 2/3 when not strict).
    public func rightColumn(_ ship: ShipFigures?) -> [Row] {
        let hull = game.ship(player.shipType)
        var rows = [
            Row(label: text.misc(255), value: player.shipName.isEmpty ? (hull?.displayName ?? "") : player.shipName),
            Row(label: text.misc(256), value: hull?.displayName ?? ""),
        ]
        if let ship {
            let speedScale = player.isStrictPlay ? 1.0 : 2.0 / 3.0
            rows.append(Row(label: text.misc(257), value: "\(ship.turnDegPerTick * 30)\(text.misc(258))"))
            rows.append(Row(label: text.misc(259), value: "\(Int((ship.thrustPerTick2 * 2500).rounded()))"))
            rows.append(Row(label: text.misc(260), value: "\(Int((ship.maxSpeedPerTick * 100 * speedScale).rounded()))"))
        }
        let word = text.misc(33)
        rows.append(Row(label: word.prefix(1).uppercased() + word.dropFirst() + ":",
                        value: OriginalText.grouped(player.credits)))
        return rows
    }

    public func dailyEconomy() -> String {
        var expenses = player.totalDailyEscortFee
        var income = (player.dominatedStellars ?? []).compactMap { game.spob($0)?.tribute }.reduce(0, +)
        for id in player.activeRanks {
            guard let r = game.rank(id) else { continue }
            if r.salaryCap < 1 || player.credits < r.salaryCap { income += r.salary }
        }
        if income < 0 { expenses -= income; income = 0 }
        let perDay = "\(text.misc(33)) \(text.misc(267))"
        if expenses > income { return "\(text.misc(264)) \(OriginalText.grouped(expenses)) \(perDay)" }
        if expenses == 0 { return "\(text.misc(265)) \(OriginalText.grouped(income)) \(perDay)" }
        return "\(text.misc(266)) \(text.misc(265)) \(OriginalText.grouped(income - expenses)) \(perDay)"
    }


    /// 0x0046a680: loaded mission cargo counts even at 0 tons.
    public var hasCargo: Bool {
        if player.cargo.values.contains(where: { $0 > 0 }) { return true }
        return player.activeMissions.contains { am in
            am.isCarryingCargo && (am.resolvedCargoType ?? game.mission(am.missionID)?.cargoType ?? -1) >= 0
        }
    }

    /// 0x0046f140: a non-abortable mission's cargo alone doesn't count.
    public var canJettison: Bool {
        let mission = PilotEconomy.missionCargo(player, game: game)
        if player.cargo.contains(where: { $0.value - (mission[$0.key] ?? 0) > 0 }) { return true }
        return player.activeMissions.contains { am in
            guard am.isCarryingCargo, let m = game.mission(am.missionID), m.canAbort else { return false }
            return (am.resolvedCargoType ?? m.cargoType) >= 0
        }
    }

    /// Cargo page as one sentence (0x0049c050): STR# 2002 #362-#366, #392, #364, #268/#269.
    public func cargo(shipCapacity: Int = 0, fleetCapacity: Int = 0) -> String {
        let held = player.cargo.filter { $0.value > 0 }.sorted { $0.key < $1.key }
        guard hasCargo, !held.isEmpty else { return text.misc(shipCapacity < fleetCapacity ? 268 : 269) }
        let fleet = shipCapacity < fleetCapacity
        var out = "\(text.misc(362)) \(text.misc(fleet ? 366 : 365)):\n\n"
        let ordered = held.filter { Commodity(rawValue: $0.key) != nil } + held.filter { Commodity(rawValue: $0.key) == nil }
        var items: [String] = []
        for (index, entry) in ordered.enumerated() {
            let (id, tons) = entry
            let name = Commodity(rawValue: id).map { game.commodityName($0) } ?? game.junk(id)?.runningTextName ?? ""
            let count = index == 0 ? text.capitalizedCountWord(tons) : text.localizedCountWord(tons)
            items.append("\(count) \(text.misc(tons == 1 ? 1 : 2)) \(text.misc(391)) \(name)")
        }
        var list = ""
        for (i, item) in items.enumerated() {
            list += item
            if i < items.count - 2 { list += ", " }
            else if i == items.count - 2 { list += (items.count > 2 ? "," : "") + " \(text.misc(392)) " }
        }
        if let first = list.first { list = first.uppercased() + list.dropFirst() }
        out += list + ".\n\n"

        let used = player.usedCargoSpace
        let free = max(0, fleetCapacity - used)
        guard free > 0 else { return out }
        let tonWord = text.misc(free == 1 ? 1 : 2)
        if fleet {
            out += "\(text.misc(364)) \(text.misc(366)):  \(OriginalText.grouped(free)) \(tonWord)"
            let inShip = max(0, shipCapacity - used)
            if inShip != free, inShip < 1 {
                out += "(\(text.misc(336)) \(text.misc(369)))"
            } else if inShip != free {
                out += "  (\(OriginalText.grouped(inShip)) \(text.misc(inShip == 1 ? 1 : 2)) \(text.misc(369)))"
            }
        } else {
            out += "\(text.misc(364)): \(OriginalText.grouped(free)) \(tonWord)"
        }
        return out
    }

    // MARK: Extras and Honors (grouped prose, 0x0049c050)

    struct OutfitGroup {
        let representative: OutfRes
        let count: Int
    }

    /// 0x0049c050: listed only with non-empty `LCName` and matching Flags 0x2000; grouped onto the first outfit with that `LCName` (0x004bd3c0).
    /// Extras sort by DispWeight descending; Honors keep slot order.
    func outfitGroups(honors: Bool) -> [OutfitGroup] {
        var firstWithName: [String: Int] = [:]
        var representative: [Int: Int] = [:]
        for outfit in game.outfits().sorted(by: { $0.id < $1.id }) where !outfit.lowercaseName.isEmpty {
            if let first = firstWithName[outfit.lowercaseName] {
                representative[outfit.id] = first
            } else {
                firstWithName[outfit.lowercaseName] = outfit.id
                representative[outfit.id] = outfit.id
            }
        }
        var totals: [Int: Int] = [:]
        for (id, n) in player.outfits where n > 0 {
            guard let outfit = game.outfit(id), !outfit.lowercaseName.isEmpty,
                  outfit.showsInRanksSection == honors, let rep = representative[id] else { continue }
            totals[rep, default: 0] += n
        }
        var groups = totals.keys.sorted().compactMap { id in
            game.outfit(id).map { OutfitGroup(representative: $0, count: totals[id] ?? 0) }
        }
        if !honors {
            groups.sort { a, b in
                let wa = Int16(truncatingIfNeeded: a.representative.displayWeight)
                let wb = Int16(truncatingIfNeeded: b.representative.displayWeight)
                return wa != wb ? wa > wb : a.representative.id < b.representative.id
            }
        }
        return groups
    }

    /// a/an for 1, STR# 137 words for 2-3, digits above. Capitalize only a word.
    func groupPhrase(_ group: OutfitGroup, capitalize: Bool) -> String {
        let outfit = group.representative
        var word: String
        switch group.count {
        case 1: word = text.article(before: outfit.lowercaseName)
        case 2, 3: word = text.localizedCountWord(group.count)
        default: word = OriginalText.grouped(group.count)
        }
        if capitalize, group.count < 4, let first = word.first { word = first.uppercased() + word.dropFirst() }
        return "\(word) \(group.count > 1 ? outfit.lowercasePluralDisplayName : outfit.lowercaseName)"
    }

    /// #270-#273, #32/#33, #392.
    public func extras(tradeInValue: Int?) -> String {
        let groups = outfitGroups(honors: false)
        guard !groups.isEmpty else { return text.misc(270) }
        let n = groups.count
        var out = text.misc(272) + "\n\n"
        for (i, group) in groups.enumerated() {
            let e = i + 1
            out += groupPhrase(group, capitalize: i == 0)
            if e <= n - 1, n > 2 { out += "," }
            if e < n - 1 { out += " " } else if e == n - 1 { out += " \(text.misc(392)) " }
        }
        if let tradeInValue, tradeInValue > 0 {
            out += ".\n\n\(text.misc(273)) \(OriginalText.grouped(tradeInValue)) \(text.misc(tradeInValue == 1 ? 32 : 33))"
        } else {
            out += "."
        }
        return out
    }

    /// #274, #271. Original glue: no "and" between trailing outfit entries, no closing period.
    public func honors() -> String {
        let ranks = player.activeRanks.compactMap { game.rank($0) }
            .filter { !$0.conversationName.isEmpty }
            .sorted { $0.weight != $1.weight ? $0.weight > $1.weight : $0.id < $1.id }
        let groups = outfitGroups(honors: true)
        let total = ranks.count + groups.count
        guard total > 0 else { return text.misc(271) }
        var out = text.misc(274) + "\n\n"
        var e = 0
        for rank in ranks {
            e += 1
            out += rank.conversationName
            if e <= total - 1 { out += "," }
            if e < total - 1 { out += " " } else if e == total - 1 { out += " \(text.misc(392)) " }
        }
        for group in groups {
            e += 1
            out += groupPhrase(group, capitalize: ranks.isEmpty && e == 1)
            if e <= total - 1 { out += ", " }
        }
        return out
    }
}
