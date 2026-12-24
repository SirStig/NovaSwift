import Foundation

/// The always-on multiplayer backbone (Layer 1). Owns a `Transport`, the local
/// player's presence, and the shared presence table — every peer's
/// who-is-in-which-system view. It keeps that view current across joins, moves,
/// and drops, and answers co-location queries. Layer 2 (per-system simulation
/// sync) builds on top of this in P1/P2.
///
/// Threading: P0 assumes callbacks arrive on a single context (true for
/// `LoopbackTransport`). Real backends will marshal onto a chosen queue before
/// mutating the session.
///
/// See `docs/development/MULTIPLAYER.md`.
public final class NetSession: TransportDelegate {
    public let localPlayerID: String
    private let transport: Transport

    public private(set) var presence: [String: PlayerPresence] = [:]

    public private(set) var sessionRules: SessionRules

    public private(set) var chatLog: [ChatMessage] = []

    public var onPresenceChanged: ((NetSession) -> Void)?
    public var onChat: ((ChatMessage) -> Void)?
    public var onRulesChanged: ((SessionRules) -> Void)?
    public var onInput: ((InputFrame, PeerID) -> Void)?
    /// Layer 2 — fired on a client when the system authority's `WorldSnapshot`
    /// arrives (peer == the authority's player id). The client reconciles the
    /// snapshot's ships into its local `World` (inject/update remote players,
    /// interpolate). See `docs/development/MULTIPLAYER.md`.
    public var onSnapshot: ((WorldSnapshot, PeerID) -> Void)?
    /// Co-op story — fired when another player's shared storyline set control bits
    /// (`NCBUpdate`). The app unions them into the local pilot's NCB vector
    /// (non-destructive). See `docs/development/MULTIPLAYER.md`.
    public var onNCB: (([Int], PeerID) -> Void)?
    public var onKicked: (() -> Void)?
    public var onTrade: ((TradeSignal, PeerID) -> Void)?
    public var onDecodeFailure: ((PeerID) -> Void)?
    /// Spoofing, non-host host messages, bad values, flooding. `strikes` counts within 30 s.
    public var onMisbehavior: ((PeerID, String, Int) -> Void)?
    public private(set) var blockedPeers: Set<PeerID> = []
    public func block(_ peer: PeerID) { blockedPeers.insert(peer) }
    public func unblock(_ peer: PeerID) { blockedPeers.remove(peer) }
    private var misbehavior = MisbehaviorTracker()
    private var chatBuckets: [PeerID: TokenBucket] = [:]
    private var clock: () -> Double = { ProcessInfo.processInfo.systemUptime }
    public func setClock(_ c: @escaping () -> Double) { clock = c }
    public private(set) var rejectedCount = 0

    private func reject(_ peer: PeerID, _ reason: String) {
        rejectedCount += 1
        let n = misbehavior.strike(peer, now: clock())
        onMisbehavior?(peer, reason, n)
    }

    private var hostID: PeerID? { transport.hostPeerID }
    private func isHost(_ peer: PeerID) -> Bool { hostID.map { $0 == peer } ?? true }

    /// Smallest id among co-located players including us; nil when alone.
    public func systemAuthorityID() -> PeerID? {
        let others = coLocatedPlayers().map(\.playerID)
        return others.isEmpty ? nil : ([localPlayerID] + others).min()
    }

    public private(set) var bannedIDs: Set<String> = []

    /// Host only: send current rules to late joiners. Must stay false on guests.
    public var providesRules = false

    /// nil or `.empty` = stock. Set before the session starts.
    public var localPluginManifest: PluginManifest?
    public private(set) var peerManifests: [String: PluginManifest] = [:]
    public var onPluginManifest: ((PluginManifest, PeerID) -> Void)?

    public init(transport: Transport, rules: SessionRules = .fullStakes) {
        self.localPlayerID = transport.localPeerID
        self.transport = transport
        self.sessionRules = rules
        transport.delegate = self
    }


    public func updateLocalPresence(name: String, systemID: Int, shipTypeHint: Int? = nil) {
        let mine = PlayerPresence(playerID: localPlayerID, name: name,
                                  currentSystemID: systemID, shipTypeHint: shipTypeHint)
        let changed = presence[localPlayerID] != mine
        presence[localPlayerID] = mine
        lastPresenceSentAt = clock()
        broadcast(.presence(mine))
        if changed { onPresenceChanged?(self) }
    }

    public func players(inSystem systemID: Int, excluding excludedID: String? = nil) -> [PlayerPresence] {
        presence.values
            .filter { $0.currentSystemID == systemID && $0.playerID != excludedID }
            .sorted { $0.playerID < $1.playerID }
    }

    public func coLocatedPlayers() -> [PlayerPresence] {
        guard let mine = presence[localPlayerID] else { return [] }
        return players(inSystem: mine.currentSystemID, excluding: localPlayerID)
    }


    public func broadcastRules(_ rules: SessionRules) {
        sessionRules = rules
        broadcast(.sessionRules(rules))
    }


    public func kick(_ playerID: String, ban: Bool = false) {
        guard playerID != localPlayerID else { return }
        if ban { bannedIDs.insert(playerID) }
        send(.kick(playerID), to: playerID)
        if presence.removeValue(forKey: playerID) != nil { onPresenceChanged?(self) }
    }

    public func ban(_ playerID: String) { kick(playerID, ban: true) }


    public func sendTrade(_ signal: TradeSignal, to peer: String) {
        send(.trade(signal), to: peer, channel: .reliable)
    }

    public func isBanned(_ playerID: String) -> Bool { bannedIDs.contains(playerID) }

    public var localDisplayName: String {
        presence[localPlayerID]?.name ?? localPlayerID
    }

    public func sendChat(_ text: String) {
        let trimmed = CrossPlayProtocol.cleanChat(text)
        guard !trimmed.isEmpty else { return }
        let message = ChatMessage(playerID: localPlayerID,
                                  senderName: localDisplayName, text: trimmed)
        appendChat(message)
        broadcast(.chat(message))
    }

    public static let maxChatLog = 200

    private func appendChat(_ message: ChatMessage) {
        chatLog.append(message)
        if chatLog.count > Self.maxChatLog { chatLog.removeFirst(chatLog.count - Self.maxChatLog) }
        onChat?(message)
    }


    /// Unreliable: the freshest frame wins.
    public func sendInput(_ frame: InputFrame, to authority: PeerID) {
        send(.input(frame), to: authority, channel: .unreliable)
    }

    public func sendSnapshot(_ snapshot: WorldSnapshot, to client: PeerID) {
        send(.snapshot(snapshot), to: client, channel: .unreliable)
    }

    public func broadcastSnapshot(_ snapshot: WorldSnapshot) {
        broadcast(.snapshot(snapshot), channel: .unreliable)
    }

    /// Reliable, since a lost story bit desyncs progress; sent only to co-located participants.
    public func sendNCB(_ setBits: [Int], to peer: PeerID) {
        guard !setBits.isEmpty else { return }
        send(.ncb(NCBUpdate(setBits: setBits)), to: peer, channel: .reliable)
    }


    private func broadcast(_ message: NetMessage, channel: NetChannel = .reliable) {
        guard let data = try? NetCodec.encode(message) else { return }
        transport.broadcast(data, channel: channel)
    }

    private func send(_ message: NetMessage, to peer: PeerID, channel: NetChannel = .reliable) {
        guard let data = try? NetCodec.encode(message) else { return }
        transport.send(data, to: peer, channel: channel)
    }


    /// A presence/rules packet the relay lost then heals itself.
    public static let presenceHeartbeatInterval = 5.0
    private var lastPresenceSentAt = 0.0

    /// Driven by incoming traffic; also callable from a host's timer.
    public func presenceHeartbeat() {
        let now = clock()
        guard let mine = presence[localPlayerID], now - lastPresenceSentAt >= Self.presenceHeartbeatInterval else { return }
        lastPresenceSentAt = now
        broadcast(.presence(mine))
    }

    public func transport(_ transport: Transport, didReceive data: Data, from peer: PeerID) {
        defer { presenceHeartbeat() }
        guard data.count <= NetLimits.maxData else { reject(peer, "oversized message"); return }
        guard let message = try? NetCodec.decode(data) else {
            onDecodeFailure?(peer)
            reject(peer, "undecodable message")
            return
        }
        switch message {
        case .presence(let raw):
            // A peer may only announce itself.
            guard raw.playerID == peer, NetValidation.valid(raw) else { reject(peer, "spoofed or invalid presence"); return }
            let p = NetValidation.sanitized(raw)
            guard !bannedIDs.contains(p.playerID) else { return }   // banned: ignore
            let changed = presence[p.playerID] != p
            presence[p.playerID] = p
            if changed { onPresenceChanged?(self) }

        case .presenceRequest:
            if let mine = presence[localPlayerID] {
                send(.presence(mine), to: peer)
            }

        case .sessionRules(let rules):
            guard isHost(peer), NetValidation.valid(rules) else { reject(peer, "session rules from a non-host"); return }
            if rules != sessionRules {
                sessionRules = rules
                onRulesChanged?(rules)
            }

        case .chat(let chat):
            // Sender id and name are ours to fill in, never the sender's word.
            guard chat.playerID == peer else { reject(peer, "chat with a forged sender"); return }
            var bucket = chatBuckets[peer] ?? TokenBucket(burst: NetLimits.chatBurst, perSecond: NetLimits.chatPerSecond, now: clock())
            let allowed = bucket.take(now: clock())
            chatBuckets[peer] = bucket
            guard allowed else { reject(peer, "chat flooding"); return }
            guard !blockedPeers.contains(peer) else { return }
            let text = CrossPlayProtocol.cleanChat(chat.text)
            guard !text.isEmpty else { return }
            // The relay server keeps its "[Server]" label.
            let name: String
            if hostID == peer, presence[peer] == nil {
                name = CrossPlayProtocol.cleanName(chat.senderName, fallback: "Server")
            } else {
                name = (presence[peer]?.name).map { CrossPlayProtocol.cleanPlayerName($0, fallback: "Pilot") }
                    ?? CrossPlayProtocol.cleanPlayerName(chat.senderName, fallback: "Pilot")
            }
            appendChat(ChatMessage(playerID: peer, senderName: name, text: text))

        case .ncb(let update):
            // Story bits only from the authority of the shared system.
            guard let authority = systemAuthorityID(), authority == peer, authority != localPlayerID else {
                reject(peer, "story bits from a peer that is not this system's authority"); return
            }
            let bits = NetValidation.sanitizedNCB(update.setBits)
            if bits.count != update.setBits.count { rejectedCount += 1 }
            if !bits.isEmpty { onNCB?(bits, peer) }

        case .kick(let targetID):
            // Only the host may kick.
            guard isHost(peer) else { reject(peer, "kick from a non-host"); return }
            if targetID == localPlayerID { onKicked?() }

        case .trade(let signal):
            guard presence[peer] != nil else { reject(peer, "trade from an unknown player"); return }
            switch signal {
            case .offer(let o):
                guard NetValidation.valid(o) else { reject(peer, "implausible trade offer"); return }
                onTrade?(.offer(TradeRules.sanitized(o)), peer)
            case .invite(let n):
                onTrade?(.invite(fromName: CrossPlayProtocol.cleanPlayerName(n, fallback: presence[peer]?.name ?? "Player")), peer)
            default: onTrade?(signal, peer)
            }

        case .pluginManifest(let manifest):
            guard NetValidation.valid(manifest) else { reject(peer, "oversized plug-in manifest"); return }
            peerManifests[peer] = manifest
            onPluginManifest?(manifest, peer)

        case .input(let frame):
            guard NetValidation.valid(frame) else { reject(peer, "implausible input"); return }
            onInput?(frame, peer)

        case .snapshot(let snapshot):
            guard snapshot.ships.count <= NetValidation.maxShips * 4 else { reject(peer, "oversized snapshot"); return }
            onSnapshot?(snapshot, peer)
        }
    }

    public func transport(_ transport: Transport, peerDidConnect peer: PeerID) {
        if let mine = presence[localPlayerID] {
            send(.presence(mine), to: peer)
        }
        send(.presenceRequest, to: peer)
        // A late joiner would otherwise keep its seed rules.
        if providesRules {
            send(.sessionRules(sessionRules), to: peer)
        }
        if let manifest = localPluginManifest {
            send(.pluginManifest(manifest), to: peer)
        }
    }

    public func transport(_ transport: Transport, peerDidDisconnect peer: PeerID) {
        peerManifests.removeValue(forKey: peer)
        chatBuckets.removeValue(forKey: peer)
        misbehavior.forget(peer)
        if presence.removeValue(forKey: peer) != nil {
            onPresenceChanged?(self)
        }
    }
}
