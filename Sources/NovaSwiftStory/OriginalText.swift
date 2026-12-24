import Foundation
import NovaSwiftKit

/// Text built from STR# 2002, 137 and 138 so total conversions can re-text it. `rand(n)` is `NovaRandom_Range(n)`.
public struct OriginalText {
    public let game: NovaGame

    public init(game: NovaGame) { self.game = game }

    /// Conditionals (0x0044a4d0) and `<…>` wildcards (0x004444f0); `<OSN>` names `speaker` (0x00426d10).
    public func expandStatusText(_ text: String, speaker: String? = nil, player: PlayerState) -> String {
        guard text.contains("{") || text.contains("<") else { return text }
        var out = text
        if out.contains("{") {
            out = NovaDescFormatter.render(out, context: NovaTextContext(
                isBitSet: { [player] in player.setBits.contains($0) }, isMale: player.isMale))
        }
        return MissionText.resolve(out, fields: nil, player: player, game: game, otherShipName: speaker)
    }

    public func misc(_ n: Int) -> String { game.stringList(2002)?.string(at: n) ?? "" }

    public enum Duration {
        public static let standard = 0xf0
        public static let landing = 0xfa
        public static let approach = 0x168
        public static let buoy = 0x1e0
        public static let hailQuote = 0x1a4
        public static let missionQuote = 0x1f4
    }

    // MARK: Dates (0x00468450 / 0x00468600)

    /// STR# 137 #13-28; `long` uses #1-12.
    public func date(_ d: GameDate, long: Bool = false, prefix: String = "", suffix: String = "") -> String {
        let month = game.stringList(137)?.string(at: long ? d.month : d.month + 12) ?? ""
        var ordinal = 28                                  // "th"
        switch d.day % 10 {
        case 1: ordinal = 25
        case 2: ordinal = 26
        case 3: ordinal = 27
        default: break
        }
        if d.day > 10 && d.day < 14 { ordinal = 28 }
        let th = game.stringList(137)?.string(at: ordinal) ?? ""
        return "\(prefix)\(month) \(d.day)\(th), \(d.year)\(suffix)"
    }

    /// Saved with the pilot; older saves use the lowest-id chär.
    public func dateAffixes(for player: PlayerState) -> (prefix: String, suffix: String) {
        if let p = player.datePrefix, let s = player.dateSuffix { return (p, s) }
        let first = game.characters().min { $0.id < $1.id }
        return (player.datePrefix ?? first?.datePrefix ?? "", player.dateSuffix ?? first?.dateSuffix ?? "")
    }

    public func date(for player: PlayerState, long: Bool = false) -> String {
        let a = dateAffixes(for: player)
        return date(player.date, long: long, prefix: a.prefix, suffix: a.suffix)
    }


    /// 0x0044f3d0: #43-#45 by rand(3) (gate #46, wormhole #47) + system + #48 + date; #49 if no stellars.
    public func arrival(system: String, player: PlayerState, hasStellars: Bool,
                        via gate: GateKind? = nil, abandonedFighters: Int = 0, rand: (Int) -> Int) -> String {
        let lead: Int
        switch gate {
        case .hypergate: lead = 46
        case .wormhole: lead = 47
        case nil: lead = 43 + rand(3)
        }
        var line = "\(misc(lead)) \(system) \(misc(48)) \(date(for: player, long: true))."
        if !hasStellars { line += " " + misc(49) }
        // #164/#165.
        if abandonedFighters > 0 {
            line += "  (\(capitalizedCountWord(abandonedFighters)) \(misc(abandonedFighters == 1 ? 164 : 165)))"
        }
        return line
    }

    public enum GateKind { case hypergate, wormhole }

    /// 0x00456134: #55-#59 by rand(5) + stellar + #60 + date.
    public func launch(stellar: String, player: PlayerState, rand: (Int) -> Int) -> String {
        "\(misc(55 + rand(5))) \(stellar) \(misc(60)) \(date(for: player))."
    }

    // MARK: Landing (0x00457580 / 0x00459950)

    public enum Body {
        case planet, station, hypergate, wormhole

        public init(_ spob: SpobRes) {
            if spob.isHypergate { self = .hypergate }
            else if spob.isWormhole { self = .wormhole }
            else if spob.isStation { self = .station }
            else { self = .planet }
        }
    }

    /// #74-#80; `pilot` is the ship's name.
    public func landingRequest(body: Body, stellar: String, pilot: String, rand: (Int) -> Int) -> String {
        var line: String
        switch body {
        case .hypergate, .wormhole:
            line = misc(74 + rand(2))
        case .station:
            line = rand(3) == 0 ? "\(stellar) \(misc(76))" : misc(77)
        case .planet:
            line = rand(3) == 0 ? "\(stellar) \(misc(78))" : misc(79)
        }
        if rand(2) == 0 { line += ", \(pilot)" }
        return line + ". " + misc(80)
    }

    /// #91-#105.
    public func landingClearance(body: Body, stellar: String, pilot: String, fee: Int,
                                 rand: (Int) -> Int) -> String {
        let base: Int
        switch body {
        case .hypergate, .wormhole: base = 91
        case .station: base = 94
        case .planet: base = 97
        }
        var line: String
        switch rand(3) {
        case 0: line = "\(misc(base)), \(pilot). "
        case 1: line = "\(pilot), \(misc(base + 1)) "
        default: line = "\(misc(base + 2)) "
        }
        line += rand(2) == 0 ? misc(100) : "\(misc(101)) \(stellar)."
        if fee > 0 {
            let feeLead: Int
            switch body {
            case .hypergate, .wormhole: feeLead = 102
            case .station: feeLead = 103
            case .planet: feeLead = 104
            }
            line += " \(misc(feeLead)) \(fee) \(misc(fee == 1 ? 32 : 33))\(misc(105))"
        }
        return line
    }

    /// #81-#83.
    public func landingDenied(body: Body) -> String {
        switch body {
        case .hypergate, .wormhole: return misc(81)
        case .station: return misc(82)
        case .planet: return misc(83)
        }
    }

    /// #65-#72.
    public func tooFar(body: Body) -> String {
        switch body {
        case .hypergate: return misc(65)
        case .wormhole: return misc(66)
        case .station: return misc(67)
        case .planet: return misc(68)
        }
    }

    public func tooFast(body: Body) -> String {
        switch body {
        case .hypergate: return misc(69)
        case .wormhole: return misc(70)
        case .station: return misc(71)
        case .planet: return misc(72)
        }
    }

    /// Inactive sprite (hidden base, offline gate): #84-#90.
    public func unableToLand(body: Body, stellar: String) -> String {
        switch body {
        case .hypergate: return "\(misc(84)) \(misc(85))"
        case .wormhole: return "\(misc(84)) \(misc(86))"
        case .station: return "\(misc(84)) \(misc(87)) \(stellar). \(misc(89))"
        case .planet: return "\(misc(84)) \(misc(88)) \(stellar). \(misc(90))"
        }
    }

    /// #61, #32/#33, #62-#64.
    public func feeUnaffordable(body: Body) -> String {
        let tail: Int
        switch body {
        case .hypergate, .wormhole: tail = 62
        case .station: tail = 63
        case .planet: tail = 64
        }
        return "\(misc(61)) \(misc(33)) \(misc(tail))"
    }


    public static func grouped(_ n: Int) -> String {
        let digits = String(abs(n))
        var out = ""
        for (i, ch) in digits.enumerated() {
            if i > 0, (digits.count - i) % 3 == 0 { out.append(",") }
            out.append(ch)
        }
        return n < 0 ? "-" + out : out
    }

    /// STR# 2002 #393/#394, STR# 137 #30-#38.
    public func countWord(_ n: Int, vowelNext: Bool = false) -> String {
        if n == 1 { return misc(vowelNext ? 394 : 393) }
        if (2...10).contains(n), let w = game.stringList(137)?.string(at: 28 + n) { return w }
        return "\(n)"
    }

    /// 0x00465d90.
    public func capitalizedCountWord(_ n: Int) -> String {
        guard (1...10).contains(n), let w = game.stringList(137)?.string(at: 28 + n), let first = w.first else {
            return Self.grouped(n)
        }
        return first.uppercased() + w.dropFirst()
    }

    public func combatRating(_ rating: Int) -> String {
        let index = CombatRating.tierIndex(forRating: rating)
        return game.stringList(138)?.string(at: index + 1) ?? CombatRating.titles[index]
    }
}
