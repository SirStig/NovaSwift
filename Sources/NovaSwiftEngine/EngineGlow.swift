import Foundation

/// Engine glow level (`ship+0xc8d4`), 0-32, changed once per raw call.
public struct EngineGlow: Sendable, Equatable {
    public static let cruise = 24
    public static let full = 32

    public internal(set) var level = 0
    /// Presentation only, so it stays off the simulation RNG.
    private var flicker = 0
    /// `ship+0xc8e4`: signed, positive clockwise.
    private var bankPhase = 0.0
    private var lastAngle: Double?

    public init() {}

    /// 0x0042a37c: level + Rand(6) - 4, hidden below 2, over 32. `steady` drops the flicker.
    public func brightness(steady: Bool = false) -> Double {
        let shown = level + (steady ? 2 : flicker) - 4
        return shown < 2 ? 0 : Double(min(shown, Self.full)) / Double(Self.full)
    }

    mutating func reroll() { flicker = Int.random(in: 0..<6) }

    mutating func fade() { if level > 0 { level -= 1 } }

    /// Hulls with shän Flags 0x0001 and 0x0002 also glow in a held turn (0x0044caa4, 0x004350ee).
    private mutating func bank(turn: Int, player: Bool) {
        let tick = OriginalClock.rawCallTickScale
        let limit = player ? 16.0 : 8.0, decay = player ? tick * 2 : tick
        if turn > 0 {
            if bankPhase < limit { bankPhase += tick }
        } else if turn < 0 {
            if bankPhase > -limit { bankPhase -= tick }
        } else {
            bankPhase = bankPhase > 0 ? max(0, bankPhase - decay) : min(0, bankPhase + decay)
        }
        let banked = player ? Double(turn) * bankPhase > 6 : abs(bankPhase) > 4
        if banked, level < Self.cruise { level += 2 }
    }

    /// Sign of the heading change since the last tick, or nil when the hull has no turn glow.
    mutating func turnSign(angle: Double, hullBanks: Bool) -> Int? {
        defer { lastAngle = angle }
        guard hullBanks else { return nil }
        let delta = lastAngle.map { angleDelta(from: $0, to: angle) } ?? 0
        return abs(delta) < 1e-6 ? 0 : (delta > 0 ? 1 : -1)
    }

    /// 0x004506c2: steps every call, so it hovers one below or at the target.
    private mutating func step(toward target: Int) { level += level < target ? 1 : -1 }

    /// 0x00450630: 24 × speed / top speed, truncated.
    static func inertialessTarget(speed: Double, topSpeed: Double) -> Int {
        guard topSpeed > 0, speed > 0 else { return 0 }
        return min(cruise, Int(min(speed / topSpeed, 2) * 24 + 1e-9))
    }

    /// Player (0x0044ca3d, 0x0044cffe, 0x004518cf). `inertialessTarget` is nil on ordinary hulls.
    mutating func tickPlayer(calls: Int, thrust: Bool, inertialessTarget: Int?, disabled: Bool, afterburner: Bool,
                             turn: Int? = nil) {
        for _ in 0..<max(0, calls) {
            if thrust, !disabled { if level < Self.cruise { level += 1 } } else { fade() }
            if let turn { bank(turn: turn, player: true) }
            if let inertialessTarget {
                if disabled { fade() } else { step(toward: inertialessTarget) }
            }
            if afterburner {
                if level < Self.full { level += thrust ? 1 : 2 }
                if level > Self.full { level -= 1 }
            }
            level = max(0, level)
        }
        if calls > 0 { reroll() }
    }

    /// Player jump: turnaround burn +3 (0x0044f325); spin-up fades twice, then +4 on the ramp (0x0044cfd9).
    mutating func tickJump(calls: Int, burning: Bool, spinUp: Bool, ramping: Bool, inertialessTarget: Int?,
                           turn: Int? = nil) {
        for _ in 0..<max(0, calls) {
            fade()
            if let turn { bank(turn: turn, player: true) }
            if spinUp { fade() }
            if burning, level < Self.cruise { level += 3 }
            if ramping, level < Self.full { level = min(level + 4, Self.full) }
            if let inertialessTarget { step(toward: inertialessTarget) }
            level = max(0, level)
        }
        if calls > 0 { reroll() }
    }

    /// NPC (0x00433050): follows the thrust command on every hull, inertialess included.
    mutating func tickNPC(calls: Int, thrustCommand: Double, effectiveThrust: Double, holdsCourse: Bool, jumping: Bool,
                          turn: Int? = nil) {
        for _ in 0..<max(0, calls) {
            if jumping, level < Self.full { level = min(level + 3, Self.full) }
            if let turn, !holdsCourse { bank(turn: turn, player: false) }
            if thrustCommand <= 0 || holdsCourse {
                fade()
            } else if thrustCommand < effectiveThrust * 2 {
                if level < Self.cruise { level += 1 } else if level > Self.cruise { level -= 1 }
            } else if level < Self.full {
                level += 1
            }
        }
        if calls > 0 { reroll() }
    }
}

extension Ship {
    var inertialessGlowTarget: Int? {
        isInertialessNow ? EngineGlow.inertialessTarget(speed: throttleSpeed, topSpeed: effectiveMaxSpeed) : nil
    }

    /// Call once per step, before the glow tick.
    func glowTurnSign() -> Int? { engineGlow.turnSign(angle: angle, hullBanks: fold.config.glowsInTurns) }

    func fadeEngineGlow(calls: Int) {
        engineGlow.tickNPC(calls: calls, thrustCommand: 0, effectiveThrust: 0, holdsCourse: false, jumping: false)
    }

    /// Co-op mirrors carry no thrust command: infer it from forward speed.
    func inferEngineGlow(calls: Int) {
        let dir = Vec2.heading(angle)
        let moving = velocity.length > stats.maxSpeed * 0.25 && velocity.x * dir.x + velocity.y * dir.y > 0
        engineGlow.tickNPC(calls: calls, thrustCommand: moving ? 1 : 0, effectiveThrust: 1, holdsCourse: false, jumping: false)
    }
}
