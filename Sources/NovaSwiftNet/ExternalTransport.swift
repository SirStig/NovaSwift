import Foundation

/// Transport pumped by the host frontend (Godot owns the sockets). Peer ids are `String(intID)` both ways.
/// A broadcast is one entry with `to == -1`. Delegate calls are synchronous; only the queues are locked, so pump from one thread.
public final class ExternalTransport: Transport {
    public struct Outgoing: Equatable {
        /// -1 = every connected peer.
        public var to: Int
        public var reliable: Bool
        public var data: [UInt8]
        public init(to: Int, reliable: Bool, data: [UInt8]) {
            self.to = to; self.reliable = reliable; self.data = data
        }
    }

    public static let broadcastTarget = -1

    public let localID: Int
    public let localPeerID: PeerID
    public weak var delegate: TransportDelegate?
    /// When set, `NetSession` accepts rules and kicks from this peer only. nil = any.
    public var hostPeerID: PeerID?

    private let lock = NSLock()
    private var peers: [Int: String] = [:]      // connected peer id -> display name hint
    private var queue: [Outgoing] = []
    private var disconnected = false
    /// Over the cap, drop the oldest unreliable packets; reliable ones are never dropped.
    public var maxQueuedPackets = 4096

    public init(localPeerID: Int) {
        self.localID = localPeerID
        self.localPeerID = String(localPeerID)
    }


    public var connectedPeers: [PeerID] {
        lock.lock(); defer { lock.unlock() }
        return peers.keys.sorted().map(String.init)
    }

    public func peerName(_ id: Int) -> String? {
        lock.lock(); defer { lock.unlock() }
        return peers[id]
    }

    public func send(_ data: Data, to peer: PeerID, channel: NetChannel) {
        guard let id = Int(peer) else { return }
        enqueue(Outgoing(to: id, reliable: channel == .reliable, data: [UInt8](data)))
    }

    public func broadcast(_ data: Data, channel: NetChannel) {
        lock.lock()
        let any = !peers.isEmpty && !disconnected
        lock.unlock()
        guard any else { return }
        enqueue(Outgoing(to: Self.broadcastTarget, reliable: channel == .reliable, data: [UInt8](data)))
    }

    public func disconnect() {
        lock.lock()
        disconnected = true
        peers.removeAll()
        lock.unlock()
    }

    private func enqueue(_ packet: Outgoing) {
        lock.lock(); defer { lock.unlock() }
        guard !disconnected else { return }
        queue.append(packet)
        if queue.count > maxQueuedPackets {
            let overflow = queue.count - maxQueuedPackets
            var dropped = 0
            queue.removeAll { p in
                if dropped < overflow, !p.reliable { dropped += 1; return true }
                return false
            }
        }
    }


    /// Safe after `disconnect()`, to flush a final packet such as a kick.
    public func drainOutgoing() -> [(to: Int, reliable: Bool, data: [UInt8])] {
        lock.lock()
        let out = queue
        queue.removeAll(keepingCapacity: true)
        lock.unlock()
        return out.map { ($0.to, $0.reliable, $0.data) }
    }

    public func receive(from peer: Int, data: [UInt8]) {
        delegate?.transport(self, didReceive: Data(data), from: String(peer))
    }

    public func peerConnected(id: Int, name: String) {
        guard id != localID else { return }
        lock.lock()
        let isNew = peers.updateValue(name, forKey: id) == nil
        let live = !disconnected
        lock.unlock()
        if isNew && live { delegate?.transport(self, peerDidConnect: String(id)) }
    }

    public func peerDisconnected(id: Int) {
        lock.lock()
        let had = peers.removeValue(forKey: id) != nil
        lock.unlock()
        if had { delegate?.transport(self, peerDidDisconnect: String(id)) }
    }
}
