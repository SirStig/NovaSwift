import Foundation

/// `contentHash` is over resource bytes, so only the same version matches.
public struct PluginRequirement: Codable, Equatable, Hashable, Sendable {
    public let id: String            // stable plug-in id (folder / file name)
    public let name: String          // display name, for the mismatch UI
    /// Gameplay plug-ins hash gameplay resources only; cosmetic ones the whole file.
    public let contentHash: String
    /// Never gates a join or enters the signature.
    public let cosmetic: Bool

    public init(id: String, name: String, contentHash: String, cosmetic: Bool = false) {
        self.id = id
        self.name = name
        self.contentHash = contentHash
        self.cosmetic = cosmetic
    }

    private enum CodingKeys: String, CodingKey { case id, name, contentHash, cosmetic }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        contentHash = try c.decode(String.self, forKey: .contentHash)
        cosmetic = try c.decodeIfPresent(Bool.self, forKey: .cosmetic) ?? false
    }
}

/// The set of enabled plug-ins a session is running, exchanged when a player
/// joins so both sides can verify they share the same content. A mismatched set
/// would silently desync the shared galaxy (a ship / outfit / system id means
/// different things on each side), so a joiner whose manifest differs from the
/// host's is blocked with an explaining diff. See `docs/development/MULTIPLAYER.md`.
public struct PluginManifest: Codable, Equatable, Sendable {
    /// Sorted by id so the signature is order-independent.
    public let plugins: [PluginRequirement]

    public init(_ plugins: [PluginRequirement]) {
        self.plugins = plugins.sorted { $0.id < $1.id }
    }

    public static let empty = PluginManifest([])

    public var isEmpty: Bool { plugins.isEmpty }
    public var count: Int { plugins.count }
    public var gameplay: [PluginRequirement] { plugins.filter { !$0.cosmetic } }
    public var cosmetic: [PluginRequirement] { plugins.filter(\.cosmetic) }
    public var gameplayOnly: PluginManifest { PluginManifest(gameplay) }

    /// FNV-1a, not `Hasher` (randomized per process). Also the Game Center `playerGroup` bucket.
    public var signature: String { String(fnvHash, radix: 16) }

    public var groupID: Int { Int(fnvHash & 0x7fff_ffff) }

    private var fnvHash: UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        func mix(_ s: String) {
            for byte in s.utf8 { h = (h ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
            h = (h ^ 0x1f) &* 0x0000_0100_0000_01b3   // field separator
        }
        for p in gameplay { mix(p.id); mix(p.contentHash) }   // sorted; cosmetic plug-ins don't count
        return h
    }

    public func isCompatible(with other: PluginManifest) -> Bool { gameplay == other.gameplay }

    public func mismatch(against host: PluginManifest) -> PluginMismatch {
        let mineByID = Dictionary(gameplay.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let hostIDs = Set(host.gameplay.map(\.id))
        var missing: [PluginRequirement] = []       // host has it, joiner lacks → install + enable
        var wrongVersion: [PluginRequirement] = []   // both have the id, different content
        for hp in host.gameplay {
            if let mine = mineByID[hp.id] {
                if mine.contentHash != hp.contentHash { wrongVersion.append(hp) }
            } else {
                missing.append(hp)
            }
        }
        let extra = gameplay.filter { !hostIDs.contains($0.id) }   // joiner has it, host doesn't → disable
        return PluginMismatch(missing: missing, extra: extra, wrongVersion: wrongVersion)
    }
}

public struct PluginMismatch: Equatable, Sendable {
    public var missing: [PluginRequirement]
    public var extra: [PluginRequirement]
    public var wrongVersion: [PluginRequirement]

    public init(missing: [PluginRequirement], extra: [PluginRequirement],
                wrongVersion: [PluginRequirement]) {
        self.missing = missing
        self.extra = extra
        self.wrongVersion = wrongVersion
    }

    public var isCompatible: Bool { missing.isEmpty && extra.isEmpty && wrongVersion.isEmpty }
}
