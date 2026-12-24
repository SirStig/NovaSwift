import Foundation
import NovaSwiftKit

// Status-bar sentences from STR# 2002 / 137, so total conversions can re-text them.

extension OriginalText {


    /// 0x00465d90, lowercase: STR# 137 #29-38, digits outside 1...10.
    public func localizedCountWord(_ n: Int) -> String {
        guard (1...10).contains(n), let w = game.stringList(137)?.string(at: 28 + n) else { return Self.grouped(n) }
        return w
    }

    /// STR# 2002 #393/#394.
    public func article(before name: String) -> String {
        let first = name.first.map { String($0).lowercased() } ?? ""
        return misc("aeiou".contains(first) && !first.isEmpty ? 394 : 393)
    }

    // MARK: Mission failure (0x004192d0, 0x00401800, 0x00443c60)

    /// #284; shown once per event.
    public var missionFailedLine: String { misc(284) }

    // MARK: Contraband scan result (Ship_ScanPlayerForContraband 0x00401800)

    public enum ScanFinding: Equatable, Sendable {
        case missionCargo
        case junk(String)
        case outfit(singular: String, plural: String, count: Int)
    }

    /// #375-#380, separators from 0x0056b000. `scanner` is the përs name, else hull class.
    public func scanDetected(scanner: String, pilot: String, finding: ScanFinding, fine: Int) -> String {
        var line = "\(scanner):  \(pilot), "
        switch finding {
        case .missionCargo:
            line += "\(misc(376)) \(misc(377)) \(misc(378)) \(misc(379))."
        case let .junk(name):
            line += "\(misc(376)) \(name) \(misc(378)) \(misc(379))."
        case let .outfit(singular, plural, count):
            line += misc(375) + " "
            if count == 1 { line += "\(article(before: singular)) \(singular)" } else { line += plural }
            line += " \(misc(379))."
        }
        if fine > 0 {
            line += " \(misc(380)) \(Self.grouped(fine)) \(misc(fine < 2 ? 32 : 33))."
        }
        return line
    }

    // MARK: Assistance (Ship_ApplyShipAiControls 0x00408150, mode 0xf)

    /// #384, snd 151.
    public func repairsComplete(shipClass: String, pilot: String) -> String {
        "\(shipClass):  \(misc(384)), \(pilot)."
    }

    /// #3, snd 151, when an ally's transfer fills fuel past 100 (0x00405590).
    public func fuelTransferComplete(shipClass: String, pilot: String) -> String {
        "\(shipClass):  \(misc(3)), \(pilot)."
    }

    // MARK: Plunder (NovaUi_RunBoardingPlunderWindow 0x00482940)

    /// #116 + #33 + #108; nothing when the hulk has none.
    public var plunderedCredits: String { "\(misc(116)) \(misc(33)) \(misc(108))" }

    /// #115, count, #1/#2, #391, name, #108; #114 if none fits.
    public func plunderedCargo(tons: Int, name: String) -> String {
        "\(misc(115)) \(Self.grouped(tons)) \(misc(tons == 1 ? 1 : 2)) \(misc(391)) \(name) \(misc(108))"
    }

    public var plunderCargoNoRoom: String { misc(114) }

    /// #115, count word, name, #108; #117 if nothing stowed.
    public func plunderedAmmo(rounds: Int, singular: String, plural: String) -> String {
        guard rounds > 0 else { return misc(117) }
        return "\(misc(115)) \(localizedCountWord(rounds)) \(rounds < 2 ? singular : plural) \(misc(108))"
    }

    /// #5 energy left over and tank not full, #4 full, #6 nothing fit.
    public func plunderedEnergy(tookAny: Bool, tankFull: Bool) -> String {
        guard tookAny else { return misc(6) }
        return misc(tankFull ? 4 : 5)
    }

    /// #106 (has its own trailing space), count words 2...10, name, #108.
    public func retrievedOutfit(count: Int, singular: String, plural: String) -> String {
        let amount: String
        if count == 1 { amount = article(before: singular) }
        else { amount = (2...10).contains(count) ? localizedCountWord(count) : Self.grouped(count) }
        let lead = misc(106)
        return "\(lead)\(lead.hasSuffix(" ") ? "" : " ")\(amount) \(count < 2 ? singular : plural) \(misc(108))"
    }

    /// Names starting with "*" take no "the".
    public func retrievedCargo(type: Int) -> String? {
        guard let name = game.stringList(4001)?.string(at: type + 1), !name.isEmpty else { return nil }
        let cargo = name.hasPrefix("*") ? String(name.dropFirst()) : "\(misc(107)) \(name)"
        let lead = misc(106)
        return "\(lead)\(lead.hasSuffix(" ") ? "" : " ")\(cargo) \(misc(108))"
    }

    /// #123.
    public var capturedAsEscortLine: String { misc(123) }

    // MARK: Bombs (Player-tick bomb fuse, the 0x0044b3d4 block)

    /// #39, name, #40/#41.
    public func bombExploded(count: Int, singular: String, plural: String) -> String {
        "\(misc(39)) \(count < 2 ? singular : plural) \(misc(count < 2 ? 40 : 41))"
    }
}
