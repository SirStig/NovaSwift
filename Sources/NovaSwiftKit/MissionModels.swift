import Foundation

// Typed decoders for the story/mission resource *bodies*: mïsn, crön, përs,
// ränk, dësc, STR#. Field offsets are the on-disk byte layout (big-endian),
// VERIFIED empirically against the real EV Nova data (791 mïsn / 125 crön /
// 31 ränk) and cross-checked against the ResForge NovaTools TMPL definitions.
// See docs/reverse-engineering/RESOURCE_FIELDS.md.
//
// All multi-byte fields are big-endian (classic Mac / QuickDraw). The bit
// expression strings (AvailBits, OnAccept, …) are NUL-terminated Mac Roman
// C-strings living in fixed-size (255-byte) fields; their grammar is handled
// by the NCB engine in the NovaSwiftStory module.

// MARK: Byte helpers (big-endian, bounds-safe)

@inline(__always) private func mi16(_ d: Data, _ off: Int) -> Int {
    guard off >= 0, off + 2 <= d.count else { return 0 }
    let base = d.startIndex + off
    let v = (Int(d[base]) << 8) | Int(d[base + 1])
    return v >= 0x8000 ? v - 0x10000 : v
}

@inline(__always) private func mu16(_ d: Data, _ off: Int) -> Int {
    guard off >= 0, off + 2 <= d.count else { return 0 }
    let base = d.startIndex + off
    return (Int(d[base]) << 8) | Int(d[base + 1])
}

@inline(__always) private func mi32(_ d: Data, _ off: Int) -> Int {
    guard off >= 0, off + 4 <= d.count else { return 0 }
    let b = d.startIndex + off
    let v = (UInt32(d[b]) << 24) | (UInt32(d[b + 1]) << 16) | (UInt32(d[b + 2]) << 8) | UInt32(d[b + 3])
    return Int(Int32(bitPattern: v))
}

@inline(__always) private func mu64(_ d: Data, _ off: Int) -> UInt64 {
    guard off >= 0, off + 8 <= d.count else { return 0 }
    let base = d.startIndex + off
    var v: UInt64 = 0
    for i in 0..<8 { v = (v << 8) | UInt64(d[base + i]) }
    return v
}

@inline(__always) private func cstr(_ d: Data, _ off: Int, _ maxLen: Int) -> String {
    guard off >= 0, off < d.count else { return "" }
    let start = d.startIndex + off
    let end = min(start + maxLen, d.endIndex)
    var bytes: [UInt8] = []
    var i = start
    while i < end {
        let b = d[i]
        if b == 0 { break }
        bytes.append(b)
        i += 1
    }
    return String(macRoman: bytes)
}

// MARK: mïsn — mission

public enum MissionShipGoal: Int, Sendable {
    case none = -1
    case destroy = 0
    case disable = 1
    case board = 2
    case escort = 3
    case observe = 4
    case rescue = 5     // ship starts disabled; player must protect / tow it
    case chaseOff = 6
}

/// `mïsn.ShipBehav`: an AI override applied to a mission's special ships that
/// replaces their normal `düde`/hull disposition (Nova Bible).
/// Distinct from `MissionShipGoal`, which
/// says what the *player* must do to those ships — this says how the ships
/// themselves behave.
public enum MissionShipBehavior: Int, Sendable {
    case standard = -1          // use the ship's normal AI
    case attackPlayer = 0       // always hostile to the player, whatever the govt
    case protectPlayer = 1      // treats the player as its leader; fights the player's enemies
    case attackStellars = 2     // attempt to destroy enemy stellar objects

    public init(raw: Int) { self = MissionShipBehavior(rawValue: raw) ?? .standard }
}

public enum MissionCargoPickup: Int, Sendable {
    case none = -1
    case atStart = 0
    case atTravelStellar = 1
    case onSpecialShip = 2
}

public enum MissionCargoDropoff: Int, Sendable {
    case none = -1
    case atTravelStellar = 0
    case atReturnStellar = 1
}

public enum MissionOfferLocation: Int, Sendable {
    case missionComputer = 0
    case bar = 1
    case persShip = 2
    case mainSpaceport = 3
    case tradeCenter = 4
    case shipyard = 5
    case outfitter = 6
    case unknown = -1
}

/// 1970 bytes: 92-byte header, seven 255-byte NCB strings, Require(8) + date increment(2) between OnAbort and OnShipDone, then button texts and weight.
public struct MissionRes: Sendable {
    public let id: Int
    public let name: String
    public let sourcePlugin: String

    public let availStellar: Int      // spob/special code where offered (-1 = any inhabited)
    public let availLocation: MissionOfferLocation
    public let availRecord: Int       // minimum legal record required
    public let availRating: Int       // minimum combat rating required
    public let availRandom: Int       // % chance to appear when eligible
    public let availShipType: Int     // required player ship (<128 / -1 = any)
    public let availBits: String      // NCB test expression gating availability

    public let travelStellar: Int
    public let returnStellar: Int
    public let cargoType: Int
    public let cargoQty: Int
    public let cargoPickup: MissionCargoPickup
    public let cargoDropoff: MissionCargoDropoff
    public let scanMask: Int

    public let pay: Int
    public let compRewardGovt: Int    // govt whose standing improves on completion
    public let compLegalReward: Int   // legal-record change on completion

    public let shipCount: Int
    public let shipSystem: Int
    public let shipDude: Int
    public let shipGoal: MissionShipGoal
    public let shipBehavior: Int
    public let shipNameStrID: Int
    public let shipStart: Int
    public let auxShipCount: Int
    public let auxShipDude: Int
    public let auxShipSystem: Int

    public let shipSubtitleStrID: Int
    public let briefText: Int
    public let quickBriefText: Int
    public let loadCargoText: Int
    public let dropCargoText: Int
    public let completionText: Int
    public let failureText: Int
    public let shipDoneText: Int
    public let refuseText: Int

    public let timeLimit: Int         // days to complete (<=0 = none)
    public let canAbort: Bool
    public let flags1: Int
    public let flags2: Int
    public let datePostIncrement: Int // days the galaxy clock advances on completion

    public let onAccept: String
    public let onRefuse: String
    public let onSuccess: String
    public let onFailure: String
    public let onAbort: String
    public let onShipDone: String

    /// @1622, 8 bytes: bits that must be met (via the player's ship/outfit/rank/
    /// cron `Contribute` fields) for this mission to be available at all — a gate
    /// distinct from, and additional to, `availBits`'s NCB test. Verified against
    /// the `mïsn` TMPL (#510): `Require@1622` sits between `OnAbort` (ending at
    /// 1367+255=1622) and `DatePostIncrement@1630`.
    public let require: UInt64

    public let acceptButton: String
    public let refuseButton: String
    public let displayWeight: Int

    public var autoAbortWhenStarted: Bool { flags1 & 0x0001 != 0 }
    /// 0x0045a3d0
    public var boardingStandsDown: Bool   { autoAbortWhenStarted && shipCount == 1 }
    /// Flags 0x0008: a jump of fuel goes to the boarded ship, drained on auto-abort (0x00447d90).
    public var costsJumpOfFuel: Bool      { flags1 & 0x0008 != 0 }
    public var cannotBeRefused: Bool      { flags1 & 0x0004 != 0 }
    /// Flags 0x0010: the aux budget is never spent (0x0041d6e0).
    public var infiniteAuxShips: Bool     { flags1 & 0x0010 != 0 }
    public var failIfScanned: Bool        { flags1 & 0x0020 != 0 }
    public var invisible: Bool            { flags1 & 0x0400 != 0 }
    public var requiresCargoSpace: Bool   { flags2 & 0x0001 != 0 }
    public var failIfPlayerDisabled: Bool { flags2 & 0x0004 != 0 }

    /// -1 means none for both; don't `abs(-1)` into a ton. 1000 and <= -2 are real cargo.
    public var carriesCargo: Bool { cargoType >= 0 && cargoQty != -1 && cargoQty != 0 }

    /// 3872 + mission id (mïsn 128 → dësc 4000).
    public var offerTextID: Int { 3872 + id }

    public var hasShipObjective: Bool {
        shipCount > 0 && shipGoal != MissionShipGoal.none
    }

    public var shipBehaviorMode: MissionShipBehavior { MissionShipBehavior(raw: shipBehavior) }

    public init(_ r: Resource) {
        id = r.id
        name = r.name
        sourcePlugin = r.pluginID
        let d = r.data

        availStellar   = mi16(d, 0)
        availLocation  = MissionOfferLocation(rawValue: mi16(d, 4)) ?? .unknown
        availRecord    = mi16(d, 6)
        availRating    = mi16(d, 8)
        availRandom    = mi16(d, 10)
        travelStellar  = mi16(d, 12)
        returnStellar  = mi16(d, 14)
        cargoType      = mi16(d, 16)
        cargoQty       = mi16(d, 18)
        cargoPickup    = MissionCargoPickup(rawValue: mi16(d, 20)) ?? .none
        cargoDropoff   = MissionCargoDropoff(rawValue: mi16(d, 22)) ?? .none
        scanMask       = mu16(d, 24)
        pay            = mi32(d, 28)
        shipCount      = mi16(d, 32)
        shipSystem     = mi16(d, 34)
        shipDude       = mi16(d, 36)
        shipGoal       = MissionShipGoal(rawValue: mi16(d, 38)) ?? .none
        shipBehavior   = mi16(d, 40)
        shipNameStrID  = mi16(d, 42)
        shipStart      = mi16(d, 44)
        compRewardGovt = mi16(d, 46)
        compLegalReward = mi16(d, 48)
        shipSubtitleStrID = mi16(d, 50)
        briefText      = mi16(d, 52)
        quickBriefText = mi16(d, 54)
        loadCargoText  = mi16(d, 56)
        dropCargoText  = mi16(d, 58)
        completionText = mi16(d, 60)
        failureText    = mi16(d, 62)
        timeLimit      = mi16(d, 64)
        canAbort       = mi16(d, 66) != 0
        shipDoneText   = mi16(d, 68)
        auxShipCount   = mi16(d, 72)
        auxShipDude    = mi16(d, 74)
        auxShipSystem  = mi16(d, 76)
        // Offsets match the original's reader (Flags @0x50, Flags2 @0x52, RefuseText @0x58, AvailShipType @0x5A).
        flags1         = mu16(d, 80)
        flags2         = mu16(d, 82)
        refuseText     = mi16(d, 88)
        availShipType  = mi16(d, 90)

        // Require(8) and datePostIncrement(2) sit between OnAbort and OnShipDone.
        availBits  = cstr(d, 92,   255)
        onAccept   = cstr(d, 347,  255)
        onRefuse   = cstr(d, 602,  255)
        onSuccess  = cstr(d, 857,  255)
        onFailure  = cstr(d, 1112, 255)
        onAbort    = cstr(d, 1367, 255)
        require    = mu64(d, 1622)
        datePostIncrement = mi16(d, 1630)
        onShipDone = cstr(d, 1632, 255)
        acceptButton = cstr(d, 1887, 32)
        refuseButton = cstr(d, 1919, 33)
        displayWeight = mi16(d, 1952)
    }
}

// MARK: crön — time-based background event

/// A decoded `crön` resource: a background event that fires when the galaxy
/// clock enters its active window and its `enableOn` test passes, then runs
/// `onStart`, holds for `duration` days, and runs `onEnd`.
///
/// Layout verified against the real game (125 crons, 822 bytes each): a
/// 24-byte fixed header, then three NCB strings at 24 / 279 / 534 — **255 /
/// 255 / 256 bytes**, not 255 each (the `crön` TMPL types `OnEnd` as `n100` =
/// 0x100 = 256 bytes, one longer than `EnableOn`/`OnStart`), then an 8-byte
/// `Contribute` + 8-byte `Require` bitmask pair and four 2-byte `NewsGovt`/
/// `GovtNewsStr` id pairs. Confirmed byte-for-byte against `crön #128`
/// "Wraith Change" (`swift run novaswift-extract raw "data/EV Nova" crön 128`):
/// 822 bytes total, `newsGovts[0] == 130` (a real govt id) and
/// `govtNewsStrs[0] == 15000` (a real `STR#` id) at their predicted offsets.
public struct CronRes: Sendable {
    public let id: Int
    public let name: String

    public let firstDay: Int, firstMonth: Int, firstYear: Int
    public let lastDay: Int, lastMonth: Int, lastYear: Int
    public let random: Int          // % chance per eligible day
    public let duration: Int        // days the event stays active
    public let preHoldoff: Int      // min days after eligible before it may start
    public let postHoldoff: Int     // min days after it ends before it may recur
    public let independentNewsStrID: Int
    public let flags: Int

    public let enableOn: String     // NCB test — must pass for the event to start
    public let onStart: String      // NCB set — applied when the event begins
    public let onEnd: String        // NCB set — applied when the event ends

    /// @790, 8 bytes: bits this event contributes (while active) toward other
    /// resources' `Require` gates (`oütf.Require`, `mïsn.Require`, `gövt.Require`).
    public let contribute: UInt64
    /// @798, 8 bytes; separate from `enableOn`.
    public let require: UInt64
    /// @806, 4×2 bytes.
    public let newsGovts: [Int]
    /// @814, 4×2 bytes.
    public let govtNewsStrs: [Int]

    public var loopStartUntilFalse: Bool { flags & 0x0001 != 0 }
    public var loopEndUntilFalse: Bool   { flags & 0x0002 != 0 }

    public init(_ r: Resource) {
        id = r.id
        name = r.name
        let d = r.data
        firstDay   = mi16(d, 0)
        firstMonth = mi16(d, 2)
        firstYear  = mi16(d, 4)
        lastDay    = mi16(d, 6)
        lastMonth  = mi16(d, 8)
        lastYear   = mi16(d, 10)
        random     = mi16(d, 12)
        duration   = mi16(d, 14)
        preHoldoff = mi16(d, 16)
        postHoldoff = mi16(d, 18)
        independentNewsStrID = mi16(d, 20)
        flags      = mu16(d, 22)
        enableOn = cstr(d, 24,  255)
        onStart  = cstr(d, 279, 255)
        onEnd    = cstr(d, 534, 256)
        contribute = mu64(d, 790)
        require    = mu64(d, 798)
        newsGovts     = (0..<4).map { mi16(d, 806 + $0 * 2) }
        govtNewsStrs  = (0..<4).map { mi16(d, 814 + $0 * 2) }
    }
}

// MARK: ränk — player standing with a government

/// Contribute(8) + Flags(2) sit between SalaryCap and the names.
public struct RankRes: Sendable {
    public let id: Int
    public let name: String

    public let weight: Int
    public let govt: Int
    public let priceModifier: Int    // % of normal prices at this govt's ports
    public let salary: Int           // credits per day
    public let salaryCap: Int        // 0 = uncapped
    /// @14, 8 bytes: bits this rank contributes (while active) toward other
    /// resources' `Require` gates — "prevent the player from buying certain
    /// items or doing certain missions until achieving a certain rank."
    public let contribute: UInt64
    public let flags: Int
    public let conversationName: String
    public let shortName: String

    public var permanent: Bool          { flags & 0x0008 != 0 }
    public var govtWontAttack: Bool     { flags & 0x0100 != 0 }
    public var canAlwaysLand: Bool      { flags & 0x0200 != 0 }
    public var freeRepairRefuel: Bool   { flags & 0x0800 != 0 }

    public init(_ r: Resource) {
        id = r.id
        name = r.name
        let d = r.data
        weight        = mi16(d, 0)
        govt          = mi16(d, 2)
        priceModifier = mi16(d, 4)
        salary        = mi32(d, 6)
        salaryCap     = mi32(d, 10)
        contribute    = mu64(d, 14)
        flags         = mu16(d, 22)
        conversationName = cstr(d, 24, 64)
        shortName        = cstr(d, 88, 64)
    }
}

// MARK: dësc — description text

/// Leading C string, then 36-byte trailer: u16 PICT (0 = none) and movie filename (up to 34 bytes).
public struct DescRes: Sendable {
    public let id: Int
    public let text: String
    public let pictureID: Int?
    public let movieFilename: String?
    /// After the 32-byte MovieFile; 0 if absent.
    public let flags: Int
    public var moviePlaysAfterText: Bool { flags & 0x0001 != 0 }
    public var movieDoubleSize: Bool { flags & 0x0002 != 0 }
    public var movieFillsScreen: Bool { flags & 0x0004 != 0 }

    public init(_ r: Resource) {
        id = r.id
        let d = r.data
        let stringEnd = d.firstIndex(of: 0) ?? d.endIndex
        text = cstr(d, 0, d.count)
        let trailerStart = min(stringEnd + 1, d.endIndex)
        guard d.distance(from: trailerStart, to: d.endIndex) >= 2 else {
            pictureID = nil; movieFilename = nil; flags = 0; return
        }
        let flagsAt = trailerStart + 34
        flags = d.distance(from: flagsAt, to: d.endIndex) >= 2
            ? (Int(d[flagsAt]) << 8) | Int(d[flagsAt + 1]) : 0
        let pid = (Int(d[trailerStart]) << 8) | Int(d[trailerStart + 1])
        pictureID = pid != 0 ? pid : nil
        let movieStart = trailerStart + 2
        let name = cstr(d, d.distance(from: d.startIndex, to: movieStart),
                        min(32, d.distance(from: movieStart, to: d.endIndex)))
        // Some records have a stray 0x01 here; treat as no file.
        movieFilename = name.trimmingCharacters(in: .controlCharacters.union(.whitespaces)).isEmpty ? nil : name
    }
}

// MARK: STR# — indexed string list

public struct StringListRes: Sendable {
    public let id: Int
    public let name: String
    public let strings: [String]

    public init(id: Int, name: String, strings: [String]) {
        self.id = id; self.name = name; self.strings = strings
    }

    public func string(at index1: Int) -> String? {
        let i = index1 - 1
        guard i >= 0, i < strings.count else { return nil }
        return strings[i]
    }

    public init(_ r: Resource) {
        id = r.id
        name = r.name
        let d = r.data
        var out: [String] = []
        guard d.count >= 2 else { strings = []; return }
        let count = mu16(d, 0)
        var off = 2
        for _ in 0..<count {
            guard off < d.count else { break }
            let len = Int(d[d.startIndex + off]); off += 1
            guard off + len <= d.count else { break }
            let s = String(macRoman: d[(d.startIndex + off)..<(d.startIndex + off + len)])
            out.append(s)
            off += len
        }
        strings = out
    }
}
