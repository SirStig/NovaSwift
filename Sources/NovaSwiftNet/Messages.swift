import Foundation


/// A player's galaxy-level presence — the always-on Layer 1 broadcast. Cheap;
/// sent on each system change plus a slow heartbeat. Drives galaxy-map markers
/// and co-location detection. See `docs/development/MULTIPLAYER.md`.
public struct PlayerPresence: Codable, Equatable, Sendable {
    public var playerID: String
    public var name: String
    public var currentSystemID: Int
    public var shipTypeHint: Int?

    public init(playerID: String, name: String, currentSystemID: Int, shipTypeHint: Int? = nil) {
        self.playerID = playerID
        self.name = name
        self.currentSystemID = currentSystemID
        self.shipTypeHint = shipTypeHint
    }
}


/// Mirror of `ControlIntent`, so the net layer has no engine dependency.
public struct NetIntent: Codable, Equatable, Sendable {
    public var turnLeft: Bool = false
    public var turnRight: Bool = false
    public var thrust: Bool = false
    public var reverse: Bool = false
    public var afterburner: Bool = false
    public var firePrimary: Bool = false
    public var fireSecondary: Bool = false
    public var desiredHeading: Double?
    public var turnScale: Double = 1

    public init() {}
}

public struct InputFrame: Codable, Equatable, Sendable {
    public var tick: UInt32
    public var seq: UInt32
    public var intent: NetIntent
    /// Turn input is relative, so replaying inputs alone never fixes heading error. Optional for older builds.
    public var pose: ShipPose?
    /// Sent on change and every ~2 s; nil otherwise (authority then uses the stock hull).
    public var loadout: ShipLoadoutNet?
    /// While true the authority removes the sender's ship.
    public var landed: Bool?
    /// Changes when the sender's ship starts over; the authority won't re-create a destroyed ship until then.
    public var lifeID: UInt32?
    /// Highest `KillCreditNet.seq` applied; stops resends.
    public var ackCreditSeq: UInt32?

    public init(tick: UInt32, seq: UInt32, intent: NetIntent, pose: ShipPose? = nil,
                loadout: ShipLoadoutNet? = nil, landed: Bool? = nil, lifeID: UInt32? = nil,
                ackCreditSeq: UInt32? = nil) {
        self.tick = tick
        self.seq = seq
        self.intent = intent
        self.pose = pose
        self.loadout = loadout
        self.landed = landed
        self.lifeID = lifeID
        self.ackCreditSeq = ackCreditSeq
    }
}

/// Rounds -1 = unlimited.
public struct WeaponMountNet: Codable, Equatable, Sendable {
    public var id: Int
    public var count: Int
    public var ammo: Int
    public init(id: Int, count: Int, ammo: Int) { self.id = id; self.count = count; self.ammo = ammo }
}

/// The client owns the max values; `shield`/`armor` only apply when the authority (re)creates the copy.
public struct ShipLoadoutNet: Codable, Equatable, Sendable {
    public var shipTypeID: Int
    public var maxShield: Double
    public var maxArmor: Double
    public var shieldRegenPerSec: Double
    public var armorRegenPerSec: Double
    public var weapons: [WeaponMountNet]
    public var shield: Double?
    public var armor: Double?
    public var rev: UInt32?

    public init(shipTypeID: Int, maxShield: Double, maxArmor: Double, shieldRegenPerSec: Double,
                armorRegenPerSec: Double, weapons: [WeaponMountNet], shield: Double? = nil,
                armor: Double? = nil, rev: UInt32? = nil) {
        self.shipTypeID = shipTypeID
        self.maxShield = maxShield; self.maxArmor = maxArmor
        self.shieldRegenPerSec = shieldRegenPerSec; self.armorRegenPerSec = armorRegenPerSec
        self.weapons = weapons
        self.shield = shield; self.armor = armor; self.rev = rev
    }

    /// A change here sends immediately; health and ammo wait for the refresh.
    public var stableKey: [Double] {
        [Double(shipTypeID), maxShield, maxArmor, shieldRegenPerSec, armorRegenPerSec]
            + weapons.flatMap { [Double($0.id), Double($0.count)] }
    }
}

/// Kill or disable credited to a client, replayed locally for rating, bounties, legal record and missions.
public struct KillCreditNet: Codable, Equatable, Sendable {
    public var seq: UInt32
    public var shipTypeID: Int
    public var government: Int
    public var missionID: Int?
    public var strength: Int
    public var disabled: Bool
    public init(seq: UInt32, shipTypeID: Int, government: Int, missionID: Int? = nil, strength: Int = 1,
                disabled: Bool = false) {
        self.seq = seq; self.shipTypeID = shipTypeID; self.government = government
        self.missionID = missionID; self.strength = strength; self.disabled = disabled
    }
}

/// Radians, 0 = +y, clockwise.
public struct ShipPose: Codable, Equatable, Sendable {
    public var x: Double, y: Double
    public var vx: Double, vy: Double
    public var angle: Double

    public init(x: Double, y: Double, vx: Double, vy: Double, angle: Double) {
        self.x = x; self.y = y; self.vx = vx; self.vy = vy; self.angle = angle
    }
}

public enum NetControlSource: String, Codable, Sendable {
    case local   // the receiving client's own ship
    case remote  // another player
    case ai      // NPC
}

public struct ShipNetState: Codable, Equatable, Sendable {
    /// Stable within one authority's world only; mirrors key off (authorityPeer, id).
    public var id: Int
    /// nil for NPCs. Receivers find their own ship by this, not by entity id.
    public var playerID: String?
    public var shipTypeID: Int
    public var government: Int
    public var name: String
    public var x: Double
    public var y: Double
    public var vx: Double
    public var vy: Double
    public var angle: Double
    public var shield: Double
    public var armor: Double
    public var control: NetControlSource
    /// Sent so the owner learns of its death. nil from older builds.
    public var destroyed: Bool?
    /// Life that died, so a late notice can't kill the next one.
    public var life: UInt32?
    /// NPC identity kept for host promotion; unknown values are ignored.
    public var aiType: Int?
    public var personID: Int?
    public var leaderID: Int?
    public var formationSlot: Int?
    public var fleetID: Int?
    public var fleetMember: Bool?
    public var escortOrder: String?
    public var behavior: Int?

    public init(id: Int, playerID: String? = nil, shipTypeID: Int = -1, government: Int = 0,
                name: String, x: Double, y: Double, vx: Double, vy: Double, angle: Double,
                shield: Double, armor: Double, control: NetControlSource, destroyed: Bool? = nil,
                life: UInt32? = nil, aiType: Int? = nil, personID: Int? = nil, leaderID: Int? = nil,
                formationSlot: Int? = nil, fleetID: Int? = nil, fleetMember: Bool? = nil,
                escortOrder: String? = nil, behavior: Int? = nil) {
        self.destroyed = destroyed; self.life = life
        self.id = id; self.playerID = playerID; self.shipTypeID = shipTypeID
        self.government = government; self.name = name
        self.x = x; self.y = y; self.vx = vx; self.vy = vy
        self.angle = angle; self.shield = shield; self.armor = armor
        self.control = control
        self.aiType = aiType; self.personID = personID; self.leaderID = leaderID
        self.formationSlot = formationSlot; self.fleetID = fleetID; self.fleetMember = fleetMember
        self.escortOrder = escortOrder; self.behavior = behavior
    }
}

/// Visual only; the client dead-reckons between snapshots.
public struct ProjectileNetState: Codable, Equatable, Sendable {
    public var ownerID: Int          // authority entity that fired it (client skips its own)
    public var x: Double
    public var y: Double
    public var vx: Double
    public var vy: Double
    public var facing: Double
    public var life: Double
    public var weaponID: Int
    public var graphicSpinID: Int?
    public var spinShots: Bool
    public var translucentShots: Bool

    public init(ownerID: Int, x: Double, y: Double, vx: Double, vy: Double, facing: Double,
                life: Double, weaponID: Int, graphicSpinID: Int?, spinShots: Bool,
                translucentShots: Bool) {
        self.ownerID = ownerID
        self.x = x; self.y = y; self.vx = vx; self.vy = vy
        self.facing = facing; self.life = life; self.weaponID = weaponID
        self.graphicSpinID = graphicSpinID; self.spinShots = spinShots
        self.translucentShots = translucentShots
    }
}

/// Visual only. `color` is [r,g,b] 0...1, nil = weapon default.
public struct BeamNetState: Codable, Equatable, Sendable {
    public var shooterID: Int        // authority entity that fired it (client skips its own)
    public var weaponID: Int
    public var fromX: Double
    public var fromY: Double
    public var toX: Double
    public var toY: Double
    public var hit: Bool
    public var width: Double
    public var color: [Double]?
    /// Defaulted so older snapshots still decode.
    public var coronaColor: [Double]?
    public var coronaFalloff: Double

    public init(shooterID: Int, weaponID: Int, fromX: Double, fromY: Double, toX: Double,
                toY: Double, hit: Bool, width: Double, color: [Double]?,
                coronaColor: [Double]? = nil, coronaFalloff: Double = 0) {
        self.shooterID = shooterID; self.weaponID = weaponID
        self.fromX = fromX; self.fromY = fromY; self.toX = toX; self.toY = toY
        self.hit = hit; self.width = width; self.color = color
        self.coronaColor = coronaColor; self.coronaFalloff = coronaFalloff
    }

    private enum CodingKeys: String, CodingKey {
        case shooterID, weaponID, fromX, fromY, toX, toY, hit, width, color, coronaColor, coronaFalloff
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        shooterID = try c.decode(Int.self, forKey: .shooterID)
        weaponID = try c.decode(Int.self, forKey: .weaponID)
        fromX = try c.decode(Double.self, forKey: .fromX)
        fromY = try c.decode(Double.self, forKey: .fromY)
        toX = try c.decode(Double.self, forKey: .toX)
        toY = try c.decode(Double.self, forKey: .toY)
        hit = try c.decode(Bool.self, forKey: .hit)
        width = try c.decode(Double.self, forKey: .width)
        color = try c.decodeIfPresent([Double].self, forKey: .color)
        coronaColor = try c.decodeIfPresent([Double].self, forKey: .coronaColor)
        coronaFalloff = try c.decodeIfPresent(Double.self, forKey: .coronaFalloff) ?? 0
    }
}

public struct EffectNetState: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var radius: Double
    public var boomID: Int?

    public init(x: Double, y: Double, radius: Double, boomID: Int?) {
        self.x = x; self.y = y; self.radius = radius; self.boomID = boomID
    }
}

public struct WorldSnapshot: Codable, Equatable, Sendable {
    public var tick: UInt32
    public var ackInputSeq: UInt32
    public var ships: [ShipNetState]
    public var shots: [ProjectileNetState]
    public var beams: [BeamNetState]
    public var effects: [EffectNetState]
    /// Client stops converging its own ship to the echo (a round trip old). nil from older builds.
    public var clientPosesAuthoritative: Bool?
    public var credits: [KillCreditNet]?
    public var ackLoadoutRev: UInt32?

    public init(tick: UInt32, ackInputSeq: UInt32, ships: [ShipNetState],
                shots: [ProjectileNetState] = [], beams: [BeamNetState] = [],
                effects: [EffectNetState] = [], clientPosesAuthoritative: Bool? = nil,
                credits: [KillCreditNet]? = nil, ackLoadoutRev: UInt32? = nil) {
        self.credits = credits
        self.ackLoadoutRev = ackLoadoutRev
        self.tick = tick
        self.ackInputSeq = ackInputSeq
        self.ships = ships
        self.shots = shots
        self.beams = beams
        self.effects = effects
        self.clientPosesAuthoritative = clientPosesAuthoritative
    }
}

/// `senderName` is embedded so messages keep their author after disconnect.
public struct ChatMessage: Codable, Equatable, Sendable {
    public var playerID: String
    public var senderName: String
    public var text: String

    public init(playerID: String, senderName: String, text: String) {
        self.playerID = playerID
        self.senderName = senderName
        self.text = text
    }
}

/// Co-op story sync: control bits the authority's storyline just **set** during
/// shared play, to union into each co-located participant's own NCB vector. Only
/// additions travel (the merge is strictly non-destructive — never clears a bit,
/// never passively copies a whole set), so players progress missions *together*
/// without ever overwriting what they've each done apart. See
/// `docs/development/MULTIPLAYER.md`.
public struct NCBUpdate: Codable, Equatable, Sendable {
    public var setBits: [Int]
    public init(setBits: [Int]) { self.setBits = setBits }
}


/// cargo = commodity id to tons, outfits = oütf id to count. Gated by `SessionRules.allowTrade`.
public struct TradeOffer: Codable, Equatable, Sendable {
    public var credits: Int
    public var cargo: [Int: Int]
    public var outfits: [Int: Int]
    public init(credits: Int = 0, cargo: [Int: Int] = [:], outfits: [Int: Int] = [:]) {
        self.credits = credits; self.cargo = cargo; self.outfits = outfits
    }
    public var isEmpty: Bool { credits == 0 && cargo.isEmpty && outfits.isEmpty }
}

public enum TradeSignal: Codable, Equatable, Sendable {
    case invite(fromName: String)
    case decline
    /// A new offer clears the receiver's acceptance.
    case offer(TradeOffer)
    case accept(Bool)
    case cancel
}


public enum NetMessage: Codable, Equatable, Sendable {
    case presence(PlayerPresence)
    case presenceRequest
    case sessionRules(SessionRules)
    case input(InputFrame)
    case snapshot(WorldSnapshot)
    case chat(ChatMessage)
    case ncb(NCBUpdate)
    /// The id is the target. A ban is a kick the host remembers.
    case kick(String)
    case trade(TradeSignal)
    case pluginManifest(PluginManifest)
}

public enum NetCodec {
    public static func encode(_ message: NetMessage) throws -> Data {
        try JSONEncoder().encode(message)
    }
    public static func decode(_ data: Data) throws -> NetMessage {
        try JSONDecoder().decode(NetMessage.self, from: data)
    }
}
