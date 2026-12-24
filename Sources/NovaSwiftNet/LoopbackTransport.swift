import Foundation

/// In-process switchboard for multi-peer tests; delivery is synchronous. Set each delegate before `connect()`.
public final class LoopbackNetwork {
    private var members: [PeerID: LoopbackTransport] = [:]

    public init() {}

    func connect(_ transport: LoopbackTransport) {
        let newcomer = transport.localPeerID
        guard members[newcomer] == nil else { return }
        // Register first so data pushed during peerDidConnect can reach the newcomer.
        members[newcomer] = transport
        for (existingID, existing) in members where existingID != newcomer {
            existing.deliverConnect(newcomer)
            transport.deliverConnect(existingID)
        }
    }

    func disconnect(_ id: PeerID) {
        guard members.removeValue(forKey: id) != nil else { return }
        for (_, other) in members { other.deliverDisconnect(id) }
    }

    func route(_ data: Data, from: PeerID, to: PeerID) {
        members[to]?.deliverData(data, from: from)
    }

    func peers(excluding id: PeerID) -> [PeerID] {
        members.keys.filter { $0 != id }
    }
}

public final class LoopbackTransport: Transport {
    public let localPeerID: PeerID
    public weak var delegate: TransportDelegate?
    private let network: LoopbackNetwork

    public init(peerID: PeerID = UUID().uuidString, network: LoopbackNetwork) {
        self.localPeerID = peerID
        self.network = network
    }

    public func connect() { network.connect(self) }

    public var connectedPeers: [PeerID] { network.peers(excluding: localPeerID) }

    public func send(_ data: Data, to peer: PeerID, channel: NetChannel) {
        network.route(data, from: localPeerID, to: peer)
    }

    public func broadcast(_ data: Data, channel: NetChannel) {
        for peer in connectedPeers { network.route(data, from: localPeerID, to: peer) }
    }

    public func disconnect() { network.disconnect(localPeerID) }

    func deliverData(_ data: Data, from peer: PeerID) {
        delegate?.transport(self, didReceive: data, from: peer)
    }
    func deliverConnect(_ peer: PeerID) {
        delegate?.transport(self, peerDidConnect: peer)
    }
    func deliverDisconnect(_ peer: PeerID) {
        delegate?.transport(self, peerDidDisconnect: peer)
    }
}
