import Foundation
import Combine
import NovaSwiftKit
import NovaSwiftNet
import NovaSwiftEngine
import NovaSwiftSync
import NovaSwiftENet
#if canImport(GameKit)
import GameKit
#endif
#if os(iOS)
import UIKit
#endif

@MainActor
final class MultiplayerSession: ObservableObject {
    @Published private(set) var isActive = false
    @Published private(set) var chatLog: [ChatMessage] = []
    @Published private(set) var presence: [String: PlayerPresence] = [:]
    @Published private(set) var unreadCount = 0
    @Published private(set) var rules: SessionRules = .fullStakes
    @Published private(set) var lobbyName = ""
    @Published private(set) var isHost = false
    @Published private(set) var localLobbies: [LobbyDescriptor] = []
    @Published var wasKicked = false
    @Published var pluginMismatch: PluginMismatch?
    @Published private(set) var pluginMismatchLobbyName = ""
    @Published private(set) var localPluginSignature = ""


    @Published private(set) var trade: TradeState?
    @Published private(set) var incomingTradeInvite: TradeInvite?
    var onTradeCommitted: ((_ give: TradeOffer, _ receive: TradeOffer) -> Void)?

    struct TradeState {
        let partnerID: String
        var partnerName: String
        var myOffer = TradeOffer()
        var theirOffer = TradeOffer()
        var myAccepted = false
        var theirAccepted = false
        var partnerJoined: Bool
    }
    struct TradeInvite: Identifiable, Equatable {
        var id: String        // inviter player id
        var name: String
    }

    /// Equals the transport's peer id; replaced when a session starts.
    private(set) var localPlayerID: String = "p-" + String(UUID().uuidString.prefix(8))

    var chatVisible = false {
        didSet { if chatVisible { unreadCount = 0 } }
    }

    private var net: NetSession?
    private var transport: Transport?


    struct ENetFailure: Equatable {
        var code: String
        var message: String
        var serverManifestJSON: String?
    }
    @Published var enetFailure: ENetFailure?
    @Published private(set) var connectingTo: String?
    @Published var hostNotice: String?
    var onSessionEnded: (() -> Void)?


    /// In memory only. The borrowed plug-in state lives in `AppModel.crossPlay.borrowedFrom` and survives reconnects.
    struct RejoinTicket: Equatable {
        var address: CrossPlayAddress
        var password: String
        var displayName: String
        var lobbyName: String
    }
    enum ReconnectState: Equatable {
        case idle
        case reconnecting(attempt: Int, of: Int)
    }
    struct LostConnection: Equatable {
        var message: String
        var ticket: RejoinTicket
    }
    @Published private(set) var reconnectState: ReconnectState = .idle
    @Published private(set) var lostConnection: LostConnection?
    private var rejoinTicket: RejoinTicket?
    private var reconnectTask: Task<Void, Never>?
    private var reconnectStartedAt = Date()
    private var reconnectAttemptsStarted = 0
    private var lastReconnectFailure: ENetFailure?
    private static let reconnectDelays: [TimeInterval] = [0, 2, 5, 10, 15]
    private static let reconnectBudget: TimeInterval = 60
    /// Mirrors `ENetTransport.Wire.idleTimeout`.
    private static let serverIdleTimeout: TimeInterval = 20
    private var localSystemID = -1
    private var localName = ""
    private var backgroundedAt: Date?
    #if os(iOS)
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    #endif

    private var enetClient: ENetTransport?
    private var reportedInvalidPeers = Set<String>()
    private var localLanded = false
    private var enetHost: ENetHostTransport?
    private var enetAnnouncer: LANBeaconService?
    private var pendingActivation: (name: String, systemID: Int, shipTypeID: Int?)?

    #if canImport(GameKit)
    var gameCenterMatch: GKMatch? { (transport as? GameKitTransport)?.gkMatch }
    #endif


    private var driver: SystemSyncDriver?
    private var localShipTypeID: Int = -1


    var playerBitsProvider: (() -> Set<Int>)?
    var pluginManifestProvider: (() -> PluginManifest)?
    private var localManifest: PluginManifest = .empty
    var onRemoteBitsEarned: ((Set<Int>) -> Void)?
    /// Seeded at session start so pre-existing bits never propagate.
    private var lastKnownBits: Set<Int> = []
    private var bitsInitialized = false

    #if canImport(MultipeerConnectivity)
    private var lobbyBrowser: MultipeerLobbyBrowser?
    #endif
    private var joinedHostID: String?


    func hostLocalLobby(lobbyName: String, displayName: String, systemID: Int,
                        shipTypeID: Int? = nil, rules: SessionRules = .fullStakes) {
        stop()
        pluginMismatch = nil
        #if canImport(MultipeerConnectivity)
        let name = lobbyName.isEmpty ? "\(displayName)'s Lobby" : lobbyName
        let manifest = pluginManifestProvider?() ?? .empty
        let mp = MultipeerTransport(playerID: localPlayerID,
                                    mode: .host(lobbyName: name, hostName: displayName),
                                    pluginCount: manifest.count, pluginSignature: manifest.signature)
        self.lobbyName = name
        isHost = true
        activate(transport: mp, displayName: displayName, systemID: systemID,
                 shipTypeID: shipTypeID, rules: rules)
        mp.start()
        #endif
    }

    func joinLocalLobby(_ lobby: LobbyDescriptor, displayName: String, systemID: Int,
                        shipTypeID: Int? = nil) {
        stop()
        pluginMismatch = nil
        #if canImport(MultipeerConnectivity)
        let mp = MultipeerTransport(playerID: localPlayerID, mode: .join(hostID: lobby.id))
        lobbyName = lobby.name
        isHost = false
        joinedHostID = lobby.id
        // Joiners adopt the host's rules on receipt; seed safe.
        activate(transport: mp, displayName: displayName, systemID: systemID,
                 shipTypeID: shipTypeID, rules: .safe, broadcastRules: false)
        mp.start()
        #endif
    }

    func startBrowsingLocalLobbies() {
        #if canImport(MultipeerConnectivity)
        stopBrowsingLocalLobbies()
        localPluginSignature = (pluginManifestProvider?() ?? .empty).signature
        let browser = MultipeerLobbyBrowser(playerID: localPlayerID)
        browser.onLobbiesChanged = { [weak self] lobbies in self?.localLobbies = lobbies }
        lobbyBrowser = browser
        browser.start()
        #endif
    }

    func stopBrowsingLocalLobbies() {
        #if canImport(MultipeerConnectivity)
        lobbyBrowser?.stop()
        lobbyBrowser = nil
        localLobbies = []
        #endif
    }

    #if canImport(GameKit)
    /// "Host" means lobby owner (rules, moderation, plug-in gate), not sim authority. Exactly one peer must be host.
    func startGameCenter(match: GKMatch, displayName: String, systemID: Int,
                         shipTypeID: Int? = nil, role: OnlineRole = .autoMatch,
                         lobbyName: String = "", rules: SessionRules = .fullStakes) {
        stop()
        pluginMismatch = nil
        let gk = GameKitTransport(match: match)
        let localID = gk.localPeerID
        let resolvedHostID: String
        switch role {
        case .hosting:
            resolvedHostID = localID
        case .guest(let hostID):
            resolvedHostID = hostID
        case .autoMatch:
            resolvedHostID = ([localID] + match.players.map(\.gamePlayerID)).min() ?? localID
        }
        let iAmHost = resolvedHostID == localID

        self.lobbyName = lobbyName.isEmpty ? "Online Lobby" : lobbyName
        isHost = iAmHost
        joinedHostID = iAmHost ? nil : resolvedHostID
        activate(transport: gk, displayName: displayName, systemID: systemID,
                 shipTypeID: shipTypeID, rules: iAmHost ? rules : .safe,
                 broadcastRules: iAmHost)
    }
    #endif

    private func activate(transport: Transport, displayName: String, systemID: Int,
                          shipTypeID: Int?, rules: SessionRules, broadcastRules: Bool = true) {
        if let shipTypeID { localShipTypeID = shipTypeID }
        localSystemID = systemID
        localName = displayName
        let session = NetSession(transport: transport, rules: rules)
        // The host must resend rules to every later peer, or they keep `.safe`.
        session.providesRules = broadcastRules
        localManifest = pluginManifestProvider?() ?? .empty
        session.localPluginManifest = localManifest
        localPlayerID = session.localPlayerID     // the transport owns the peer id
        wire(session)
        self.transport = transport
        net = session
        configureTrade()
        let drv = SystemSyncDriver(session: session, localSystemID: systemID)
        drv.onNotAuthority = { [weak self] in self?.bitsInitialized = false }
        drv.onAuthorityPostStep = { [weak self] net, peers in self?.propagateEarnedBits(net: net, to: peers) }
        drv.isLocalPlayerLanded = localLanded
        driver = drv
        reportedInvalidPeers.removeAll()
        // `sendReport` is thread-safe. ENet only.
        if let enet = transport as? ENetTransport {
            session.onMisbehavior = { peer, why, strikes in
                if strikes == 5, let id = Int(peer) { enet.sendReport(target: id, reason: "invalid", detail: why) }
            }
            drv.onInvalidMessage = { [weak self] peer, why in
                // Once per peer: the server counts distinct reporters.
                guard let self, let id = Int(peer), self.reportedInvalidPeers.insert(peer).inserted else { return }
                enet.sendReport(target: id, reason: "invalid", detail: why)
            }
        }
        self.rules = rules
        session.updateLocalPresence(name: displayName, systemID: systemID,
                                    shipTypeHint: localShipTypeID >= 0 ? localShipTypeID : nil)
        if broadcastRules { session.broadcastRules(rules) }
        isActive = true
        syncPresence()
    }

    func stop() {
        let wasLive = isActive
        reconnectTask?.cancel(); reconnectTask = nil
        reconnectState = .idle
        lostConnection = nil
        rejoinTicket = nil
        backgroundedAt = nil
        endBackgroundTask()
        enetClient?.onEvent = nil; enetHost?.onEvent = nil    // no callbacks (or re-entry) while we tear down
        enetClient?.stopPumping()
        enetHost?.stopPumping()
        enetAnnouncer?.stopAnnouncing()
        transport?.disconnect()
        enetClient?.disconnect()      // no-op when already closed
        enetClient = nil; enetHost = nil; enetAnnouncer = nil
        connectingTo = nil; pendingActivation = nil
        net = nil
        transport = nil
        driver?.reset()
        driver = nil
        reportedInvalidPeers.removeAll()
        lastKnownBits = []
        bitsInitialized = false
        isActive = false
        isHost = false
        joinedHostID = nil
        lobbyName = ""
        tradeCoord.reset()
        trade = nil
        incomingTradeInvite = nil
        chatLog = []
        presence = [:]
        unreadCount = 0
        if wasLive { onSessionEnded?() }
    }


    /// Async; callbacks run on main.
    func joinENet(address: CrossPlayAddress, password: String, displayName: String, systemID: Int,
                  shipTypeID: Int?, label: String) {
        stop()
        pluginMismatch = nil
        enetFailure = nil
        wasKicked = false
        let manifest = pluginManifestProvider?() ?? .empty
        let t = ENetTransport(config: .init(host: address.host, port: address.port, displayName: displayName,
                                            password: password, gameVersion: CrossPlayProtocol.appVersion,
                                            manifestJSON: ENetTransport.manifestJSON(manifest)))
        enetClient = t
        lobbyName = label.isEmpty ? address.formatted : label
        isHost = false
        joinedHostID = String(ENetTransport.Wire.serverID)
        pendingActivation = (displayName, systemID, shipTypeID)
        rejoinTicket = RejoinTicket(address: address, password: password, displayName: displayName, lobbyName: lobbyName)
        t.onEvent = { [weak self, weak t] event in
            MainActor.assumeIsolated { if let self, let t { self.handleENet(event, from: t) } }
        }
        do {
            try t.connect()
        } catch {
            enetClient = nil
            rejoinTicket = nil
            enetFailure = ENetFailure(code: "bad_request", message: "Couldn't start connecting to \(address.formatted).", serverManifestJSON: nil)
            return
        }
        connectingTo = address.formatted
        t.startPumping(interval: 1.0 / 60.0, queue: .main)
    }

    private func handleENet(_ event: ENetTransport.Event, from t: ENetTransport) {
        guard t === enetClient else { return }
        let attempting = reconnectState != .idle && pendingActivation != nil
        switch event {
        case .connected(let serverName, _, _, _, _):
            guard let p = pendingActivation else { return }
            pendingActivation = nil
            connectingTo = nil
            if !serverName.isEmpty { lobbyName = serverName; rejoinTicket?.lobbyName = serverName }
            activate(transport: t, displayName: p.name, systemID: p.systemID, shipTypeID: p.shipTypeID,
                     rules: .safe, broadcastRules: false)
            if reconnectState != .idle {
                reconnectTask?.cancel(); reconnectTask = nil
                reconnectState = .idle
                lastReconnectFailure = nil
            }
        case .rejected(let code, let message):
            let manifest = t.rejectServerManifest
            let failure = ENetFailure(code: code, message: message, serverManifestJSON: manifest)
            // "full" may be our own dead slot still held by the server.
            if attempting, code == "full" || code == "refused" { reconnectAttemptFailed(failure); return }
            if attempting { reconnectGiveUp(failure); return }
            endENetClient()
            enetFailure = failure
        case .kicked:
            stop()
            wasKicked = true
        case .timedOut(let message):
            if attempting {
                reconnectAttemptFailed(ENetFailure(code: "timeout", message: message, serverManifestJSON: nil))
            } else if isActive {
                beginReconnect(message: message, code: "timeout", from: t)       // the idle timeout: transport loss
            } else {
                endENetClient()
                enetFailure = ENetFailure(code: "timeout", message: message, serverManifestJSON: nil)
            }
        case .disconnected(let reason):
            guard t.state == .closed else { return }
            if attempting {
                reconnectAttemptFailed(ENetFailure(code: "disconnected", message: reason, serverManifestJSON: nil))
            } else if isActive {
                beginReconnect(message: reason, code: "disconnected", from: t)   // socket lost without a kick/refusal
            } else {
                endENetClient()
            }
        case .chat:
            break     // the in-session chat rides NetSession; this is the transport's fallback only
        }
    }


    /// Keeps scene, pilot, plug-ins and sync driver; kicks, bans and Leave never get here.
    private func beginReconnect(message: String, code: String, from t: ENetTransport) {
        guard isActive, !isHost, reconnectState == .idle, rejoinTicket != nil, net != nil else {
            endENetClient()
            enetFailure = ENetFailure(code: code, message: message, serverManifestJSON: nil)
            return
        }
        let peers = t.inner.connectedPeers
        t.onEvent = nil
        t.stopPumping()
        t.disconnect()
        enetClient = nil
        pendingActivation = nil
        connectingTo = nil
        // Empty presence clears the driver's authority and mirrors.
        for p in peers { net?.transport(t, peerDidDisconnect: p) }
        driver?.forceResync()
        // Trades can't survive: both ids change.
        tradeCoord.reset()
        refreshTrade()
        tradeNotice = "Trade cancelled: connection lost."
        incomingTradeInvite = nil
        syncPresence()
        lastReconnectFailure = ENetFailure(code: code, message: message, serverManifestJSON: nil)
        reconnectStartedAt = Date()
        reconnectAttemptsStarted = 0
        reconnectState = .reconnecting(attempt: 0, of: Self.reconnectDelays.count)
        scheduleReconnectAttempt()
    }

    private func scheduleReconnectAttempt() {
        guard case .reconnecting = reconnectState else { return }
        let index = reconnectAttemptsStarted
        guard index < Self.reconnectDelays.count else {
            reconnectGiveUp(lastReconnectFailure ?? ENetFailure(code: "timeout", message: "The server stopped responding.", serverManifestJSON: nil))
            return
        }
        let delay = Self.reconnectDelays[index]
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            guard !Task.isCancelled, let self else { return }
            self.startReconnectAttempt()
        }
    }

    private func startReconnectAttempt() {
        guard case .reconnecting = reconnectState, let ticket = rejoinTicket else { return }
        if reconnectAttemptsStarted > 0, Date().timeIntervalSince(reconnectStartedAt) > Self.reconnectBudget {
            reconnectGiveUp(lastReconnectFailure ?? ENetFailure(code: "timeout", message: "The server stopped responding.", serverManifestJSON: nil))
            return
        }
        reconnectAttemptsStarted += 1
        reconnectState = .reconnecting(attempt: reconnectAttemptsStarted, of: Self.reconnectDelays.count)
        let manifest = pluginManifestProvider?() ?? .empty
        // A fresh transport gets a new peer id; the old slot may linger until timeout.
        let t = ENetTransport(config: .init(host: ticket.address.host, port: ticket.address.port, displayName: ticket.displayName,
                                            password: ticket.password, gameVersion: CrossPlayProtocol.appVersion,
                                            manifestJSON: ENetTransport.manifestJSON(manifest)))
        t.connectTimeout = 6
        enetClient = t
        pendingActivation = (localName.isEmpty ? ticket.displayName : localName, localSystemID,
                             localShipTypeID >= 0 ? localShipTypeID : nil)
        t.onEvent = { [weak self, weak t] event in
            MainActor.assumeIsolated { if let self, let t { self.handleENet(event, from: t) } }
        }
        do {
            try t.connect()
        } catch {
            discardAttemptClient()
            reconnectAttemptFailed(ENetFailure(code: "timeout", message: "Couldn't reach \(ticket.address.formatted).", serverManifestJSON: nil))
            return
        }
        t.startPumping(interval: 1.0 / 60.0, queue: .main)
    }

    private func discardAttemptClient() {
        enetClient?.onEvent = nil
        enetClient?.stopPumping()
        enetClient?.disconnect()
        enetClient = nil
        pendingActivation = nil
        connectingTo = nil
    }

    private func reconnectAttemptFailed(_ failure: ENetFailure) {
        lastReconnectFailure = failure
        discardAttemptClient()
        scheduleReconnectAttempt()
    }

    private func reconnectGiveUp(_ failure: ENetFailure) {
        let ticket = rejoinTicket
        let retryableLater = !["banned", "password", "proto", "version", "plugins", "bad_request"].contains(failure.code)
        stop()
        enetFailure = ENetFailure(code: failure.code,
                                  message: retryableLater ? "Lost the connection to the server and couldn't get back in. \(failure.message)" : failure.message,
                                  serverManifestJSON: failure.serverManifestJSON)
        if retryableLater, let ticket { lostConnection = LostConnection(message: enetFailure?.message ?? failure.message, ticket: ticket) }
    }

    func cancelReconnect() {
        guard reconnectState != .idle else { return }
        let ticket = rejoinTicket
        stop()
        enetFailure = ENetFailure(code: "disconnected", message: "Disconnected from the server.", serverManifestJSON: nil)
        if let ticket { lostConnection = LostConnection(message: "Disconnected from the server.", ticket: ticket) }
    }

    func dismissLostConnection() { lostConnection = nil }


    /// On iOS a background task keeps the ENet pump alive for ~25 s.
    func appDidEnterBackground() {
        guard isActive, enetClient != nil, reconnectState == .idle else { return }
        backgroundedAt = Date()
        #if os(iOS)
        endBackgroundTask()
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "NovaSwift.multiplayer") { [weak self] in
            MainActor.assumeIsolated { self?.endBackgroundTask() }
        }
        #endif
    }

    func appDidBecomeActive() {
        let away = backgroundedAt.map { Date().timeIntervalSince($0) } ?? 0
        backgroundedAt = nil
        #if os(iOS)
        let keptAlive = backgroundTask != .invalid
        endBackgroundTask()
        #else
        let keptAlive = true      // desktop never suspends the pump
        #endif
        guard isActive, !isHost, reconnectState == .idle, let t = enetClient else { return }
        if t.state == .closed {
            beginReconnect(message: "The connection was lost while the app was in the background.", code: "timeout", from: t)
        } else if !keptAlive, away >= Self.serverIdleTimeout {
            beginReconnect(message: "The connection was lost while the app was in the background.", code: "timeout", from: t)
        }
    }

    private func endBackgroundTask() {
        #if os(iOS)
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
        #endif
    }

    /// Keeps `enetFailure`.
    private func endENetClient() {
        let failure = enetFailure
        stop()
        enetFailure = failure
    }

    func hostENet(lobbyName: String, displayName: String, systemID: Int, shipTypeID: Int?, rules: SessionRules,
                  port: Int, password: String, maxPlayers: Int, announcer: LANBeaconService?,
                  requirements: PluginRequirements) throws {
        stop()
        pluginMismatch = nil
        enetFailure = nil
        hostNotice = nil
        let name = lobbyName.isEmpty ? "\(displayName)'s Game" : lobbyName
        let manifest = pluginManifestProvider?() ?? .empty
        let cfg = ENetHostTransport.Config(
            port: port, maxPlayers: maxPlayers, serverName: name, hostName: displayName, password: password,
            gameVersion: CrossPlayProtocol.appVersion, manifestJSON: ENetTransport.manifestJSON(manifest),
            rulesJSON: CrossPlayProtocol.rulesJSON(rules), rulesName: CrossPlayProtocol.presetName(rules),
            requirements: requirements)
        let h = ENetHostTransport(config: cfg)
        try h.start()
        h.onEvent = { [weak self] event in
            MainActor.assumeIsolated { self?.handleENetHost(event) }
        }
        self.lobbyName = name
        isHost = true
        joinedHostID = nil
        enetHost = h
        activate(transport: h, displayName: displayName, systemID: systemID, shipTypeID: shipTypeID,
                 rules: rules, broadcastRules: true)
        h.startPumping(interval: 1.0 / 60.0, queue: .main)
        if let announcer {
            enetAnnouncer = announcer
            let fallback = ServerBeacon(name: name, players: 1, max: maxPlayers, port: port)
            _ = announcer.startAnnouncing(gamePort: port, provider: { [weak h] in h?.beacon() ?? fallback })
        }
    }

    private func handleENetHost(_ event: ENetHostTransport.Event) {
        switch event {
        case .refused(let code, _, _) where code == "plugins":
            hostNotice = "A player couldn't join: their gameplay plug-ins don't match yours."
        case .refused(let code, _, _) where code == "password":
            hostNotice = "A player was refused: wrong password."
        case .versionNote(_, let name, let theirs, _):
            hostNotice = "\(name) runs NovaSwift \(theirs) (you run \(CrossPlayProtocol.appVersion)). Same protocol, so they can play."
        case .peerJoined, .peerLeft:
            syncPresence()
        default: break
        }
    }


    var players: [PlayerPresence] {
        presence.values.sorted {
            if $0.playerID == hostPlayerID { return true }
            if $1.playerID == hostPlayerID { return false }
            return $0.name < $1.name
        }
    }

    var hostPlayerID: String? { isHost ? localPlayerID : joinedHostID }

    func kick(_ playerID: String) {
        guard isHost else { return }
        net?.kick(playerID)
        if let id = Int(playerID) { enetHost?.kick(id) }
        syncPresence()
    }

    func ban(_ playerID: String) {
        guard isHost else { return }
        net?.ban(playerID)
        if let id = Int(playerID) { enetHost?.kick(id, reason: "Banned by the host.", ban: true) }
        syncPresence()
    }

    func updateRules(_ newRules: SessionRules) {
        guard isHost else { return }
        rules = newRules
        net?.broadcastRules(newRules)
        enetHost?.updateRules(json: CrossPlayProtocol.rulesJSON(newRules), name: CrossPlayProtocol.presetName(newRules))
    }


    // `TradeCoordinator` is shared with Godot; this only mirrors it.

    var tradeHoldings: (() -> (credits: Int, cargo: [Int: Int], outfits: [Int: Int]))?
    @Published var tradeNotice: String?
    private let tradeCoord = TradeCoordinator()
    private var tradeMyName = "Captain"

    private func configureTrade() {
        tradeCoord.send = { [weak self] signal, peer in self?.net?.sendTrade(signal, to: peer) }
        tradeCoord.allowTrade = { [weak self] in self?.rules.allowTrade ?? false }
        tradeCoord.localName = { [weak self] in self?.tradeMyName ?? "Captain" }
        tradeCoord.partnerName = { [weak self] in self?.presence[$0]?.name }
        tradeCoord.isPresent = { [weak self] in self?.presence[$0] != nil }
        tradeCoord.offerCheck = { [weak self] offer in
            guard let h = self?.tradeHoldings?() else { return nil }
            return TradeRules.covers(offer, credits: h.credits, cargo: h.cargo, outfits: h.outfits) ? nil : "You don't have all of that to give."
        }
        tradeCoord.swapCheck = { [weak self] give, _ in
            guard let h = self?.tradeHoldings?() else { return nil }
            return TradeRules.covers(give, credits: h.credits, cargo: h.cargo, outfits: h.outfits) ? nil : "You no longer have everything you offered."
        }
        tradeCoord.commit = { [weak self] give, receive in self?.onTradeCommitted?(give, receive) }
        tradeCoord.onEvent = { [weak self] event in
            guard let self else { return }
            if case .failed(let why) = event { self.tradeNotice = why }
            self.refreshTrade()
        }
        tradeCoord.reset()
        refreshTrade()
    }

    private func refreshTrade() {
        if let l = tradeCoord.live {
            trade = TradeState(partnerID: l.partnerID, partnerName: l.partnerName, myOffer: l.myOffer,
                               theirOffer: l.theirOffer, myAccepted: l.myAccepted, theirAccepted: l.theirAccepted,
                               partnerJoined: l.partnerJoined)
        } else { trade = nil }
        incomingTradeInvite = tradeCoord.incoming.map { TradeInvite(id: $0.id, name: $0.name) }
    }

    func canTrade(with playerID: String) -> Bool {
        playerID != localPlayerID && tradeCoord.canTrade(with: playerID)
    }

    func inviteTrade(with playerID: String, myName: String) {
        guard canTrade(with: playerID) else { return }
        tradeMyName = myName
        tradeNotice = tradeCoord.invite(playerID)
    }

    func acceptTradeInvite() { tradeCoord.respond(accept: true) }
    func declineTradeInvite() { tradeCoord.respond(accept: false) }

    /// Any change resets both acceptances.
    func updateMyOffer(_ offer: TradeOffer) { tradeNotice = tradeCoord.setOffer(offer) }

    func setTradeAccepted(_ accepted: Bool) { tradeNotice = tradeCoord.setAccepted(accepted) }

    func cancelTrade() { tradeCoord.cancel() }

    private func handleTrade(_ signal: TradeSignal, from peer: String) { tradeCoord.handle(signal, from: peer) }

    private func pruneTradeIfPartnerGone() {
        if let t = tradeCoord.live, presence[t.partnerID] == nil { tradeCoord.peerLeft(t.partnerID) }
        if let inv = tradeCoord.incoming, presence[inv.id] == nil { tradeCoord.peerLeft(inv.id) }
    }


    func updatePresence(systemID: Int, name: String, shipTypeID: Int? = nil) {
        if let shipTypeID { localShipTypeID = shipTypeID }
        localSystemID = systemID
        if !name.isEmpty { localName = name }
        driver?.setLocalSystem(systemID)   // new system ⇒ fresh world ⇒ drop mirrors
        net?.updateLocalPresence(name: name, systemID: systemID,
                                 shipTypeHint: localShipTypeID >= 0 ? localShipTypeID : nil)
        syncPresence()
    }

    func sendChat(_ text: String) {
        net?.sendChat(text)
    }

    func players(inSystem systemID: Int) -> [PlayerPresence] {
        net?.players(inSystem: systemID, excluding: localPlayerID) ?? []
    }

    var localDisplayName: String { net?.localDisplayName ?? "" }


    /// Local only.
    func blockPlayer(_ id: String) {
        net?.block(id)
        chatLog = chatLog.filter { $0.playerID != id }
    }

    /// No-op for Game Center.
    func reportPlayer(_ id: String, reason: String = "abuse") {
        guard let enet = enetClient, let n = Int(id) else { return }
        enet.sendReport(target: n, reason: reason)
    }

    private func wire(_ session: NetSession) {
        session.onChat = { [weak self] message in
            guard let self else { return }
            self.chatLog = session.chatLog.filter { !session.blockedPeers.contains($0.playerID) }
            if !self.chatVisible && message.playerID != self.localPlayerID {
                self.unreadCount += 1
            }
        }
        session.onPresenceChanged = { [weak self] _ in self?.syncPresence() }
        session.onRulesChanged = { [weak self] rules in self?.rules = rules }
        session.onInput = { [weak self] frame, peer in self?.driver?.receiveInput(frame, from: peer) }
        session.onSnapshot = { [weak self] snapshot, peer in self?.driver?.receiveSnapshot(snapshot, from: peer) }
        session.onNCB = { [weak self] bits, _ in self?.onRemoteBitsEarned?(Set(bits)) }
        session.onKicked = { [weak self] in
            self?.stop()
            self?.wasKicked = true
        }
        session.onTrade = { [weak self] signal, peer in self?.handleTrade(signal, from: peer) }
        session.onPluginManifest = { [weak self] manifest, peer in
            self?.handlePeerPluginManifest(manifest, from: peer)
        }
    }

    /// Both sides gate; the host's kick backstops a modified client.
    private func handlePeerPluginManifest(_ manifest: PluginManifest, from peer: String) {
        if isHost {
            if !manifest.isCompatible(with: localManifest) {
                net?.kick(peer)
                if let id = Int(peer) { enetHost?.kick(id, reason: "Your plug-ins don't match the host's.") }   // drop the link too (else a ghost)
                syncPresence()
            }
        } else if peer == joinedHostID {
            let mismatch = localManifest.mismatch(against: manifest)
            if !mismatch.isCompatible {
                pluginMismatchLobbyName = lobbyName
                pluginMismatch = mismatch     // drives the explaining sheet
                stop()                        // leave — we can't play here as-is
            }
        }
    }

    private func syncPresence() {
        presence = net?.presence ?? [:]
        pruneTradeIfPartnerGone()
    }


    var isSyncingSystem: Bool { isActive && driver?.currentAuthorityID != nil }

    /// A landed player isn't simulated.
    func setLocalLanded(_ landed: Bool) {
        localLanded = landed
        driver?.isLocalPlayerLanded = landed
    }

    func syncPreStep(world: World) {
        guard isActive, let driver, net != nil else { return }
        driver.syncPreStep(world: world)    // while reconnecting this runs solo: presence is empty, mirrors get cleared
    }

    func syncPostStep(world: World) {
        guard isActive, reconnectState == .idle, let driver, net != nil else { return }
        driver.syncPostStep(world: world)
    }

    /// Additions only. The first call just seeds the baseline, so existing bits don't leak.
    private func propagateEarnedBits(net: NetSession, to peers: [String]) {
        guard let bits = playerBitsProvider?() else { return }
        if !bitsInitialized { lastKnownBits = bits; bitsInitialized = true; return }
        let added = bits.subtracting(lastKnownBits)
        lastKnownBits = bits
        guard !added.isEmpty, !peers.isEmpty else { return }
        let list = Array(added)
        for peer in peers { net.sendNCB(list, to: peer) }
    }
}
