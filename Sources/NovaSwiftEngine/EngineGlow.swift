import Foundation

/// This step's turn: +1 right, -1 left.
struct HullTurn {
    var direction = 0
    /// The game is steering, not the turn keys; the bank then follows the ramp alone (0x00450591).
    var assisted = false
    /// shän Flags 0x0001 and 0x0002 together.
    var glows = false
}

/// Banking pose of hulls with shän Flags 0x0001, stepped once per raw call.
public struct HullBank: Sendable, Equatable {
    /// `ship+0xc8f8`: +1 right, -1 left.
    public internal(set) var direction = 0
    /// `ship+0xc8e4`: signed ramp, positive right.
    var phase = 0.0

    private mutating func ramp(_ turn: Int, limit: Double, decay: Double) {
        let tick = OriginalClock.rawCallTickScale
        if turn > 0 {
            if phase < limit { phase += tick }
        } else if turn < 0 {
            if phase > -limit { phase -= tick }
        } else {
            phase = phase > 0 ? max(0, phase - decay) : min(0, phase + decay)
        }
    }

    private func side(past threshold: Double) -> Int { phase > threshold ? 1 : phase < -threshold ? -1 : 0 }

    /// 0x0044ca6b: a key turn banks past 6 ticks and levels on release.
    mutating func tickPlayer(_ turn: HullTurn) {
        ramp(turn.direction, limit: 16, decay: OriginalClock.rawCallTickScale * 2)
        let ramped = side(past: 6)
        direction = turn.assisted || ramped == turn.direction ? ramped : 0
    }

    /// 0x00433050: past 4 ticks.
    mutating func tickNPC(_ turn: HullTurn) {
        ramp(turn.direction, limit: 8, decay: OriginalClock.rawCallTickScale)
        direction = side(past: 4)
    }
}

/// Engine glow level (`ship+0xc8d4`), 0-32, changed once per raw call.
public struct EngineGlow: Sendable, Equatable {
    public static let cruise = 24
    public static let full = 32

    public internal(set) var level = 0
    /// Presentation only, so it stays off the simulation RNG.
    private var flicker = 0
    public internal(set) var bank = HullBank()

    public init() {}

    /// 0x0042a37c: level + Rand(6) - 4, hidden below 2, over 32. `steady` drops the flicker.
    public func brightness(steady: Bool = false) -> Double {
        let shown = level + (steady ? 2 : flicker) - 4
        return shown < 2 ? 0 : Double(min(shown, Self.full)) / Double(Self.full)
    }

    mutating func reroll() { flicker = Int.random(in: 0..<6) }

    mutating func fade() { if level > 0 { level -= 1 } }

    /// Hulls with shän Flags 0x0001 and 0x0002 also glow in a held turn (0x0044cb7f, 0x004350ee).
    private mutating func turnGlow(_ turn: HullTurn) {
        if turn.glows, bank.direction != 0, level < Self.cruise { level += 2 }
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
                             turn: HullTurn? = nil) {
        for _ in 0..<max(0, calls) {
            if thrust, !disabled { if level < Self.cruise { level += 1 } } else { fade() }
            if let turn { bank.tickPlayer(turn); turnGlow(turn) }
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
    /// `resetsBank`: jump timer past 30 (0x0044cbe9).
    mutating func tickJump(calls: Int, burning: Bool, spinUp: Bool, ramping: Bool, inertialessTarget: Int?,
                           turn: HullTurn? = nil, resetsBank: Bool = false) {
        for _ in 0..<max(0, calls) {
            fade()
            if let turn { bank.tickPlayer(turn); turnGlow(turn) }
            if resetsBank { bank.phase = 0 }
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
                          turn: HullTurn? = nil) {
        for _ in 0..<max(0, calls) {
            if jumping, level < Self.full { level = min(level + 3, Self.full) }
            if var turn {
                if holdsCourse { turn.direction = 0 }
                bank.tickNPC(turn)
                turnGlow(turn)
                // Under thrust the bank follows the turn at once.
                if thrustCommand > 0, !holdsCourse, !turn.assisted { bank.direction = turn.direction }
            }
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

    /// Which banking set to draw: +1 left, -1 right, as shän orders them.
    public var bankSign: Int { -engineGlow.bank.direction }

    /// nil on hulls that don't bank.
    var bankInput: HullTurn? {
        guard fold.config.banks else { return nil }
        return HullTurn(direction: turnDirection, assisted: turnAssisted, glows: fold.config.glowsInTurns)
    }

    /// Co-op ships are posed by the network, so read their turn from the heading.
    func inferNetworkTurn(_ dt: Double) {
        defer { lastTurnAngle = angle }
        guard remotePlayer != nil || networkMirror, let last = lastTurnAngle else { return }
        turnAssisted = true
        let delta = angleDelta(from: last, to: angle)
        if turnDirection == 0, abs(delta) > 0.2 * dt { turnDirection = delta > 0 ? 1 : -1 }
    }

    func fadeEngineGlow(calls: Int) {
        engineGlow.tickNPC(calls: calls, thrustCommand: 0, effectiveThrust: 0, holdsCourse: false, jumping: false)
    }

    /// Co-op mirrors carry no thrust command: infer it from forward speed.
    func inferEngineGlow(calls: Int) {
        let dir = Vec2.heading(angle)
        let moving = velocity.length > stats.maxSpeed * 0.25 && velocity.x * dir.x + velocity.y * dir.y > 0
        engineGlow.tickNPC(calls: calls, thrustCommand: moving ? 1 : 0, effectiveThrust: 1, holdsCourse: false, jumping: false,
                           turn: bankInput)
    }
}
