import Foundation

/// snd 370. 0x0044aa70: every 60th frame (~47.6 Hz, FL-01), on a new threat (0x00410060), play it and, if volume pref < 2, blink cicn 18000/18001 for 30 steps.
public struct RedAlertCue: Sendable {
    /// `DAT_00597992`
    public private(set) var frame = 0
    private var threatAtLastCheck = false
    /// `DAT_00734c18`; shown while > 0.
    public private(set) var blink = 0

    public init() {}

    public mutating func advance(rawCalls: Int, lowVolume: Bool, inEscapePod: Bool,
                                 threat: () -> Bool) -> Bool {
        var play = false
        for _ in 0..<max(0, rawCalls) {
            if frame % 60 == 0 {
                let previous = threatAtLastCheck
                threatAtLastCheck = threat()
                if threatAtLastCheck, !previous, !inEscapePod {
                    play = true
                    if lowVolume { blink = 30 }
                }
            }
            if blink > 0, frame % 5 == 0 { blink -= 1 }
            frame = frame >= 0x7FFF ? 0 : frame + 1
        }
        return play
    }

    public var blinkFrame: Int? { blink > 0 ? blink & 1 : nil }
}

extension World {
    public var lastEscortOrderChanged: Bool {
        get { originalAI.lastEscortOrderChanged }
        set { originalAI.lastEscortOrderChanged = newValue }
    }

    public var isPlayerDeathTimerRunning: Bool {
        playerDeathReportedForEject && !playerDeathSequenceOver && !playerDeathEjected
    }
}

/// Escort Commands panel (0x0049e430, 0x0049e8d0): E opens, 1-5 pick All or an EscortType (0-3), F/D/V/C order it.
/// Holds 0x1e0 ticks at 60 Hz then fades; while open, keys 1-5 read as up elsewhere (0x00469ca0).
public struct EscortCommandPanel: Sendable, Equatable {
    /// 0...0x20 (`DAT_007354b4`)
    public private(set) var level = 0
    /// 60 Hz ticks (`DAT_00597978`).
    public private(set) var stamp: Double = 0
    /// -1 All, else EscortType (`DAT_007cab54`).
    public private(set) var group = -1
    /// `DAT_007354c4`
    public private(set) var orders = [0, 0, 0, 0]
    private var liveCount = -1
    public static let holdTicks: Double = 0x1e0

    public init() {}

    public var isOpen: Bool { level > 0 }

    public enum EResult: Equatable, Sendable { case opened, noEscorts, closed }

    public mutating func pressE(hasEscorts: Bool, now: Double) -> EResult {
        if isOpen { level = 0; return .closed }
        guard hasEscorts else { return .noEscorts }
        group = -1
        show(now)
        return .opened
    }

    /// `k` 0-4: 0 selects All, k selects EscortType k-1.
    @discardableResult
    public mutating func pressGroupKey(_ k: Int, hasCategory: (Int) -> Bool, now: Double) -> Bool {
        guard isOpen, (0...4).contains(k) else { return false }
        let picked = k == 0 || hasCategory(k - 1)
        if picked {
            group = k - 1
            show(now)
        }
        stamp = now
        return picked
    }

    /// F 2 attack, D 1 defend, V 4 hold, C 0 formation, Alt-C 3 return to hangar. nil = every escort.
    public mutating func order(_ code: Int) -> Int? {
        if group == -1 || !isOpen {
            orders = [code, code, code, code]
            return nil
        }
        orders[group] = code
        return group
    }

    public mutating func orderTaken(now: Double) { if isOpen { show(now) } }

    /// Call once per spaceflight frame.
    public mutating func tick(frames: Int, now: Double, liveEscorts: Int, fighterOut: (Int) -> Bool) {
        for i in 0..<4 where orders[i] == 3 && !fighterOut(i) { orders[i] = 0 }
        guard isOpen else { liveCount = -1; return }
        if liveEscorts != liveCount {
            if liveEscorts == 0 { stamp = 0; group = -1 }
            liveCount = liveEscorts
        }
        if now > stamp + Self.holdTicks { level = max(0, level - frames) }
    }

    private mutating func show(_ now: Double) {
        level = 0x20
        stamp = now
    }
}

extension World {
    public struct EscortRoster: Sendable, Equatable {
        public var perCategory = [0, 0, 0, 0]
        /// Not disabled or destroyed.
        public var live = 0
        public var fighterOut = [false, false, false, false]
        public var any: Bool { perCategory.contains { $0 > 0 } }
    }

    public func playerEscortRoster() -> EscortRoster {
        var r = EscortRoster()
        for ship in npcs where ship.isAlive && ship.brain?.leaderID == Self.playerEntityID {
            let c = originalAI.hull(of: ship, world: self).escortClass
            guard (0..<4).contains(c) else { continue }
            r.perCategory[c] += 1
            if !ship.disabled { r.live += 1 }
            if ship.carrierID != nil { r.fighterOut[c] = true }
        }
        return r
    }
}
