#if canImport(MultipeerConnectivity)
import Foundation
import MultipeerConnectivity

/// MultipeerConnectivity transport, lobby-scoped. `displayName` carries the player id.
/// Needs `NSLocalNetworkUsageDescription` and `NSBonjourServices`.
public final class MultipeerTransport: NSObject, Transport {
    public enum Mode: Equatable {
        case host(lobbyName: String, hostName: String)
        case join(hostID: String)
    }

    public let localPeerID: PeerID
    public weak var delegate: TransportDelegate?

    private let mode: Mode
    private let myPeer: MCPeerID
    private let session: MCSession
    private let serviceType: String
    /// `discoveryInfo` is fixed at construction, so a new player count needs a new advertiser.
    private var advertiser: MCNearbyServiceAdvertiser?
    private let browser: MCNearbyServiceBrowser?
    private let callbackQueue: DispatchQueue
    private var advertising = false

    private let pluginCount: Int
    private let pluginSignature: String

    public init(playerID: PeerID, mode: Mode,
                serviceType: String = "novaswift-mp",
                pluginCount: Int = 0, pluginSignature: String = "",
                callbackQueue: DispatchQueue = .main) {
        self.localPeerID = playerID
        self.mode = mode
        self.myPeer = MCPeerID(displayName: playerID)
        self.serviceType = serviceType
        self.pluginCount = pluginCount
        self.pluginSignature = pluginSignature
        self.session = MCSession(peer: myPeer, securityIdentity: nil, encryptionPreference: .required)
        switch mode {
        case .host:
            self.browser = nil
        case .join:
            self.browser = MCNearbyServiceBrowser(peer: myPeer, serviceType: serviceType)
        }
        self.callbackQueue = callbackQueue
        super.init()
        session.delegate = self
        if case .host = mode { rebuildAdvertiser() }
        browser?.delegate = self
    }

    public func start() {
        advertising = true
        advertiser?.startAdvertisingPeer()
        browser?.startBrowsingForPeers()
    }

    private var advertisedCount: Int { session.connectedPeers.count + 1 }

    private func rebuildAdvertiser() {
        guard case let .host(lobbyName, hostName) = mode else { return }
        advertiser?.stopAdvertisingPeer()
        let info = [
            DiscoveryKey.lobby: lobbyName,
            DiscoveryKey.host: hostName,
            DiscoveryKey.count: String(advertisedCount),
            DiscoveryKey.pluginCount: String(pluginCount),
            DiscoveryKey.pluginSig: pluginSignature,
        ]
        let next = MCNearbyServiceAdvertiser(peer: myPeer, discoveryInfo: info, serviceType: serviceType)
        next.delegate = self
        advertiser = next
        if advertising { next.startAdvertisingPeer() }
    }

    public var connectedPeers: [PeerID] { session.connectedPeers.map(\.displayName) }

    public func send(_ data: Data, to peer: PeerID, channel: NetChannel) {
        guard let mc = session.connectedPeers.first(where: { $0.displayName == peer }) else { return }
        try? session.send(data, toPeers: [mc], with: sendMode(channel))
    }

    public func broadcast(_ data: Data, channel: NetChannel) {
        let peers = session.connectedPeers
        guard !peers.isEmpty else { return }
        try? session.send(data, toPeers: peers, with: sendMode(channel))
    }

    public func disconnect() {
        advertising = false
        advertiser?.stopAdvertisingPeer()
        browser?.stopBrowsingForPeers()
        session.disconnect()
    }

    private func sendMode(_ channel: NetChannel) -> MCSessionSendDataMode {
        channel == .reliable ? .reliable : .unreliable
    }
}

enum DiscoveryKey {
    static let lobby = "lobby"
    static let host = "host"
    static let count = "n"      // current player count (host + joiners)
    static let pluginCount = "pc"   // enabled plug-in count
    static let pluginSig = "ps"     // plug-in-set signature (compat hint)
}

extension MultipeerTransport: MCSessionDelegate {
    public func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        let name = peerID.displayName
        callbackQueue.async { [weak self] in
            guard let self else { return }
            switch state {
            case .connected:
                self.rebuildAdvertiser()    // host: roster grew — re-advertise the count
                self.delegate?.transport(self, peerDidConnect: name)
            case .notConnected:
                self.rebuildAdvertiser()    // host: roster shrank — re-advertise the count
                self.delegate?.transport(self, peerDidDisconnect: name)
            case .connecting:   break
            @unknown default:   break
            }
        }
    }

    public func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        let name = peerID.displayName
        callbackQueue.async { [weak self] in
            guard let self else { return }
            self.delegate?.transport(self, didReceive: data, from: name)
        }
    }

    public func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    public func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
    public func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}
}

extension MultipeerTransport: MCNearbyServiceAdvertiserDelegate {
    public func advertiser(_ advertiser: MCNearbyServiceAdvertiser,
                           didReceiveInvitationFromPeer peerID: MCPeerID,
                           withContext context: Data?,
                           invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        // Accept any invite; kick/ban happens in `NetSession`.
        invitationHandler(true, session)
    }
}

extension MultipeerTransport: MCNearbyServiceBrowserDelegate {
    public func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID,
                        withDiscoveryInfo info: [String: String]?) {
        // Invite only the chosen host, never a mesh.
        guard case let .join(hostID) = mode, peerID.displayName == hostID else { return }
        browser.invitePeer(peerID, to: session, withContext: nil, timeout: 30)
    }

    public func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {}
}

public final class MultipeerLobbyBrowser: NSObject {
    private let browser: MCNearbyServiceBrowser
    private let callbackQueue: DispatchQueue
    /// Called on `callbackQueue`.
    public var onLobbiesChanged: (([LobbyDescriptor]) -> Void)?

    private var found: [String: LobbyDescriptor] = [:]   // hostID → lobby

    public init(playerID: PeerID, serviceType: String = "novaswift-mp",
                callbackQueue: DispatchQueue = .main) {
        self.browser = MCNearbyServiceBrowser(peer: MCPeerID(displayName: playerID),
                                              serviceType: serviceType)
        self.callbackQueue = callbackQueue
        super.init()
        browser.delegate = self
    }

    public func start() { browser.startBrowsingForPeers() }
    public func stop() { browser.stopBrowsingForPeers() }

    public var lobbies: [LobbyDescriptor] {
        found.values.sorted { $0.name < $1.name }
    }

    private func publish() {
        let list = lobbies
        callbackQueue.async { [weak self] in self?.onLobbiesChanged?(list) }
    }
}

extension MultipeerLobbyBrowser: MCNearbyServiceBrowserDelegate {
    public func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID,
                        withDiscoveryInfo info: [String: String]?) {
        let name = info?[DiscoveryKey.lobby] ?? "Lobby"
        let host = info?[DiscoveryKey.host] ?? peerID.displayName
        let count = info?[DiscoveryKey.count].flatMap(Int.init) ?? 1
        let pluginCount = info?[DiscoveryKey.pluginCount].flatMap(Int.init) ?? 0
        let pluginSig = info?[DiscoveryKey.pluginSig] ?? ""
        found[peerID.displayName] = LobbyDescriptor(id: peerID.displayName, name: name,
                                                    hostName: host, playerCount: max(1, count),
                                                    pluginCount: pluginCount, pluginSignature: pluginSig)
        publish()
    }

    public func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        if found.removeValue(forKey: peerID.displayName) != nil { publish() }
    }
}
#endif
