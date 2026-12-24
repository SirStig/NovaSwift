import Foundation

public struct LobbyDescriptor: Identifiable, Equatable, Sendable {
    public var id: String            // host player id
    public var name: String          // lobby display name
    public var hostName: String      // host's pilot name
    public var playerCount: Int
    public var pluginCount: Int
    /// Only a hint; the full manifest is checked on join.
    public var pluginSignature: String
    public init(id: String, name: String, hostName: String, playerCount: Int = 1,
                pluginCount: Int = 0, pluginSignature: String = "") {
        self.id = id; self.name = name; self.hostName = hostName
        self.playerCount = playerCount
        self.pluginCount = pluginCount
        self.pluginSignature = pluginSignature
    }
}

/// Peer id is the player id in every backend; backends map their own handles during handshake.
public typealias PeerID = String

public enum NetChannel: Sendable {
    case reliable
    case unreliable
}

public protocol TransportDelegate: AnyObject {
    func transport(_ transport: Transport, didReceive data: Data, from peer: PeerID)
    func transport(_ transport: Transport, peerDidConnect peer: PeerID)
    func transport(_ transport: Transport, peerDidDisconnect peer: PeerID)
}

public protocol Transport: AnyObject {
    var localPeerID: PeerID { get }
    var connectedPeers: [PeerID] { get }
    var delegate: TransportDelegate? { get set }

    func send(_ data: Data, to peer: PeerID, channel: NetChannel)
    func broadcast(_ data: Data, channel: NetChannel)
    func disconnect()
    /// Fixed host (ENet relay is peer "1"); `NetSession` accepts host-only messages from it alone. nil = none known.
    var hostPeerID: PeerID? { get }
}

public extension Transport {
    var hostPeerID: PeerID? { nil }
    func broadcast(_ data: Data, channel: NetChannel) {
        for peer in connectedPeers { send(data, to: peer, channel: channel) }
    }
}
