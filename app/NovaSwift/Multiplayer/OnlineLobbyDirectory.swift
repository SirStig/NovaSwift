#if canImport(CloudKit) && canImport(GameKit)
import Foundation
import CloudKit
import GameKit
import NovaSwiftNet

/// A public directory of open online lobbies, so players can *find* a game instead
/// of only being invited to one.
///
/// **Why this exists at all:** GameKit has no way to browse other people's open
/// matches over the internet. `GKMatchmaker.queryActivity` returns a bare count,
/// and `startBrowsingForNearbyPlayers` is local Wi-Fi only. So the lobby list has
/// to live somewhere else. CloudKit's public database is that somewhere: Apple
/// hosts it, which keeps the project's "we host no servers" rule (docs/development/MULTIPLAYER.md)
/// intact.
///
/// **The division of labour:** CloudKit only ever carries *discovery* — an advert
/// and a knock at the door. It never carries gameplay. Once a host accepts a knock
/// it sends a real Game Center invite, and the match, the transport, and every byte
/// of simulation still ride `GKMatch` exactly as before. That keeps the directory
/// off the hot path: if CloudKit is slow or unavailable, invites and quick match
/// still work and only the browsable list degrades.
///
/// **Join is accept-gated.** Listing a lobby doesn't let you into it. A join writes
/// a `JoinRequest` the host sees and must approve; the host's Game Center invite is
/// the only thing that actually forms the match. A stranger can therefore never
/// pull themselves into your game, and your `gamePlayerID` is all they ever learn.
///
/// **Setup this depends on (can't be done from code):** the CloudKit container
/// `iCloud.com.houseofkac.novaswift` needs the `Lobby` and `JoinRequest` record
/// types with queryable/sortable indexes, and the schema promoted to Production
/// before a release build can see it. See `docs/development/MULTIPLAYER.md`.
@MainActor
final class OnlineLobbyDirectory: ObservableObject {
    @Published private(set) var lobbies: [OnlineLobby] = []
    @Published private(set) var joinRequests: [OnlineJoinRequest] = []
    @Published var outgoingRequest: OutgoingRequestState = .none
    /// Never fatal: invites and quick match don't go through the directory.
    @Published var status: DirectoryStatus = .idle

    enum DirectoryStatus: Equatable {
        case idle
        case loading
        case unavailable(String)
        case ready
    }

    enum OutgoingRequestState: Equatable {
        case none
        case sending
        case waiting(lobbyID: String)
        case failed(String)
    }

    /// Two missed heartbeats and the lobby is delisted.
    private static let heartbeatInterval: TimeInterval = 30
    private static let staleAfter: TimeInterval = 75
    private static let requestExpiry: TimeInterval = 180

    /// Pulled each heartbeat so the player count doesn't stay at its publish-time value.
    var liveStateProvider: (() -> (playerCount: Int, isOpen: Bool))?

    private let database = CKContainer(identifier: "iCloud.com.houseofkac.novaswift").publicCloudDatabase
    private var heartbeatTask: Task<Void, Never>?
    private var browseTask: Task<Void, Never>?
    private var requestPollTask: Task<Void, Never>?
    private var requestTimeoutTask: Task<Void, Never>?
    private var publishedLobbyID: CKRecord.ID?
    private var publishedHostID: String?
    /// We can't delete records we didn't create. Keyed by time too: the record name repeats, and id alone would blacklist a declined player.
    private var dismissedRequests: [String: Date] = [:]


    /// Publish before any `GKMatch` exists (`minPlayers = 2`, so a lone host has none). Best-effort.
    func publish(_ lobby: OnlineLobby) async {
        await withdraw()        // never leave a previous advert of ours orphaned
        // Random, not the player id: public record names are squattable and only the creator can write one.
        let recordID = CKRecord.ID(recordName: UUID().uuidString)
        let record = CKRecord(recordType: "Lobby", recordID: recordID)
        lobby.apply(to: record)
        publishedLobbyID = recordID
        publishedHostID = lobby.hostPlayerID
        do {
            _ = try await database.modifyRecords(saving: [record], deleting: [],
                                                 savePolicy: .allKeys).saveResults
            status = .ready
            startHeartbeat()
            startPollingJoinRequests(lobbyID: lobby.hostPlayerID)
        } catch {
            publishedLobbyID = nil
            publishedHostID = nil
            status = .unavailable(Self.explain(error))
        }
    }

    func updatePublished(playerCount: Int, isOpen: Bool) async {
        guard let recordID = publishedLobbyID else { return }
        do {
            let record = try await database.record(for: recordID)
            record["playerCount"] = playerCount as CKRecordValue
            record["isOpen"] = (isOpen ? 1 : 0) as CKRecordValue
            record["updatedAt"] = Date() as CKRecordValue
            _ = try await database.modifyRecords(saving: [record], deleting: [],
                                                 savePolicy: .allKeys).saveResults
        } catch {
        }
    }

    func withdraw() async {
        heartbeatTask?.cancel(); heartbeatTask = nil
        requestPollTask?.cancel(); requestPollTask = nil
        joinRequests = []
        dismissedRequests = [:]
        guard let recordID = publishedLobbyID else { return }
        publishedLobbyID = nil
        publishedHostID = nil
        _ = try? await database.modifyRecords(saving: [], deleting: [recordID])
    }

    private func startHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.heartbeatInterval))
                guard let self, !Task.isCancelled else { return }
                let live = self.liveStateProvider?() ?? (playerCount: 1, isOpen: true)
                await self.updatePublished(playerCount: live.playerCount, isOpen: live.isOpen)
            }
        }
    }


    /// Polls to avoid APNs plumbing. Incompatible lobbies are listed, not filtered.
    func startBrowsing() {
        browseTask?.cancel()
        status = .loading
        browseTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshLobbies()
                try? await Task.sleep(for: .seconds(6))
            }
        }
    }

    func stopBrowsing() {
        browseTask?.cancel(); browseTask = nil
        lobbies = []
    }

    private func refreshLobbies() async {
        let cutoff = Date().addingTimeInterval(-Self.staleAfter)
        let predicate = NSPredicate(format: "isOpen == 1 AND updatedAt > %@", cutoff as NSDate)
        let query = CKQuery(recordType: "Lobby", predicate: predicate)
        query.sortDescriptors = [NSSortDescriptor(key: "updatedAt", ascending: false)]
        do {
            let (results, _) = try await database.records(matching: query, resultsLimit: 50)
            let found = results.compactMap { try? $0.1.get() }.compactMap(OnlineLobby.init(record:))
            lobbies = found.filter { $0.hostPlayerID != publishedHostID }
            status = .ready
        } catch {
            status = .unavailable(Self.explain(error))
        }
    }


    /// Only asks; an accepting host sends a Game Center invite.
    func requestJoin(lobby: OnlineLobby, playerID: String, playerName: String,
                     pluginSignature: String) async {
        outgoingRequest = .sending
        let name = Self.requestRecordName(lobbyID: lobby.hostPlayerID, playerID: playerID)
        let record = CKRecord(recordType: "JoinRequest", recordID: CKRecord.ID(recordName: name))
        record["lobbyID"] = lobby.hostPlayerID as CKRecordValue
        record["playerID"] = playerID as CKRecordValue
        record["playerName"] = playerName as CKRecordValue
        record["pluginSignature"] = pluginSignature as CKRecordValue
        record["createdAt"] = Date() as CKRecordValue
        do {
            _ = try await database.modifyRecords(saving: [record], deleting: [],
                                                 savePolicy: .allKeys).saveResults
            outgoingRequest = .waiting(lobbyID: lobby.hostPlayerID)
            startRequestTimeout(lobbyID: lobby.hostPlayerID, playerID: playerID)
        } catch {
            outgoingRequest = .failed(Self.explain(error))
        }
    }

    /// There's no rejection signal (neither side can write the other's records), so time out.
    private func startRequestTimeout(lobbyID: String, playerID: String) {
        requestTimeoutTask?.cancel()
        requestTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.requestExpiry))
            guard let self, !Task.isCancelled,
                  self.outgoingRequest == .waiting(lobbyID: lobbyID) else { return }
            await self.deleteMyRequest(lobbyID: lobbyID, playerID: playerID)
            self.outgoingRequest = .failed("No answer from the host. Try again, or ask them for an invite.")
        }
    }

    /// Deterministic per (lobby, player), so spamming Join can't flood a host.
    private static func requestRecordName(lobbyID: String, playerID: String) -> String {
        "\(lobbyID)-\(playerID)"
    }

    private func deleteMyRequest(lobbyID: String, playerID: String) async {
        let id = CKRecord.ID(recordName: Self.requestRecordName(lobbyID: lobbyID, playerID: playerID))
        _ = try? await database.modifyRecords(saving: [], deleting: [id])
    }

    func cancelJoinRequest(lobbyID: String, playerID: String) async {
        requestTimeoutTask?.cancel(); requestTimeoutTask = nil
        outgoingRequest = .none
        await deleteMyRequest(lobbyID: lobbyID, playerID: playerID)
    }

    private func startPollingJoinRequests(lobbyID: String) {
        requestPollTask?.cancel()
        requestPollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshJoinRequests(lobbyID: lobbyID)
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func refreshJoinRequests(lobbyID: String) async {
        // We can't delete guests' records, so stale knocks have to age out.
        let cutoff = Date().addingTimeInterval(-Self.requestExpiry)
        let predicate = NSPredicate(format: "lobbyID == %@ AND createdAt > %@",
                                    lobbyID, cutoff as NSDate)
        let query = CKQuery(recordType: "JoinRequest", predicate: predicate)
        query.sortDescriptors = [NSSortDescriptor(key: "createdAt", ascending: true)]
        guard let (results, _) = try? await database.records(matching: query, resultsLimit: 20)
        else { return }
        joinRequests = results.compactMap { try? $0.1.get() }
            .compactMap(OnlineJoinRequest.init(record:))
            .filter { request in
                guard let answeredAt = dismissedRequests[request.id] else { return true }
                return request.createdAt > answeredAt
            }
    }

    /// Local only: CloudKit lets just a record's creator write it, so the host can't delete a `JoinRequest`.
    func resolveJoinRequest(_ request: OnlineJoinRequest) async {
        dismissedRequests[request.id] = request.createdAt
        joinRequests.removeAll { $0.id == request.id }
    }

    func clearMyJoinRequest(playerID: String) async {
        guard case .waiting(let lobbyID) = outgoingRequest else {
            outgoingRequest = .none
            return
        }
        await cancelJoinRequest(lobbyID: lobbyID, playerID: playerID)
    }

    private static func explain(_ error: Error) -> String {
        guard let ck = error as? CKError else { return error.localizedDescription }
        switch ck.code {
        case .notAuthenticated:
            return "Sign in to iCloud to browse online lobbies. Invites and Quick Match still work without it."
        case .networkUnavailable, .networkFailure:
            return "Can't reach iCloud. Check your connection."
        case .quotaExceeded:
            return "iCloud quota exceeded."
        case .unknownItem:
            return "The lobby directory isn't set up for this build yet."
        case .serverRejectedRequest, .invalidArguments:
            return "iCloud rejected the request — the lobby directory may not be deployed for this build."
        default:
            return ck.localizedDescription
        }
    }
}


struct OnlineLobby: Identifiable, Equatable {
    var id: String { hostPlayerID }
    /// Game Center `gamePlayerID`; who sends the accepted invite.
    var hostPlayerID: String
    var name: String
    var hostName: String
    var playerCount: Int
    var maxPlayers: Int
    var pluginCount: Int
    /// `PluginManifest.signature`. Advisory; the handshake on connect is authoritative.
    var pluginSignature: String
    var allowPvP: Bool
    var isOpen: Bool
    var updatedAt: Date

    var isFull: Bool { playerCount >= maxPlayers }

    func apply(to record: CKRecord) {
        record["name"] = name as CKRecordValue
        record["hostName"] = hostName as CKRecordValue
        record["hostPlayerID"] = hostPlayerID as CKRecordValue
        record["playerCount"] = playerCount as CKRecordValue
        record["maxPlayers"] = maxPlayers as CKRecordValue
        record["pluginCount"] = pluginCount as CKRecordValue
        record["pluginSignature"] = pluginSignature as CKRecordValue
        record["allowPvP"] = (allowPvP ? 1 : 0) as CKRecordValue
        record["isOpen"] = (isOpen ? 1 : 0) as CKRecordValue
        record["updatedAt"] = updatedAt as CKRecordValue
    }

    init(hostPlayerID: String, name: String, hostName: String, playerCount: Int,
         maxPlayers: Int, pluginCount: Int, pluginSignature: String,
         allowPvP: Bool, isOpen: Bool = true, updatedAt: Date = Date()) {
        self.hostPlayerID = hostPlayerID
        self.name = name
        self.hostName = hostName
        self.playerCount = playerCount
        self.maxPlayers = maxPlayers
        self.pluginCount = pluginCount
        self.pluginSignature = pluginSignature
        self.allowPvP = allowPvP
        self.isOpen = isOpen
        self.updatedAt = updatedAt
    }

    init?(record: CKRecord) {
        guard let hostPlayerID = record["hostPlayerID"] as? String,
              let updatedAt = record["updatedAt"] as? Date else { return nil }
        self.hostPlayerID = hostPlayerID
        self.updatedAt = updatedAt
        name = record["name"] as? String ?? "Lobby"
        hostName = record["hostName"] as? String ?? "Captain"
        playerCount = record["playerCount"] as? Int ?? 1
        maxPlayers = record["maxPlayers"] as? Int ?? 4
        pluginCount = record["pluginCount"] as? Int ?? 0
        pluginSignature = record["pluginSignature"] as? String ?? ""
        allowPvP = (record["allowPvP"] as? Int ?? 0) == 1
        isOpen = (record["isOpen"] as? Int ?? 1) == 1
    }
}

struct OnlineJoinRequest: Identifiable, Equatable {
    /// `"<lobbyID>-<playerID>"`.
    var id: String
    var lobbyID: String
    var playerID: String
    var playerName: String
    var pluginSignature: String
    var createdAt: Date

    init?(record: CKRecord) {
        guard let lobbyID = record["lobbyID"] as? String,
              let playerID = record["playerID"] as? String else { return nil }
        id = record.recordID.recordName
        self.lobbyID = lobbyID
        self.playerID = playerID
        playerName = record["playerName"] as? String ?? "Captain"
        pluginSignature = record["pluginSignature"] as? String ?? ""
        createdAt = record["createdAt"] as? Date ?? Date()
    }
}
#endif
